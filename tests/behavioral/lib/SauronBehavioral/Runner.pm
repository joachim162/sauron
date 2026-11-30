package SauronBehavioral::Runner;
use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(
  execute_scenario_on_path
  run_suite
  capture_bundle
  compare_bundles
);

use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Find qw(find);
use Digest::SHA qw(sha256_hex);
use SauronBehavioral::Observation qw(validate_observation);
use JSON::PP ();
use POSIX qw(strftime);

use SauronBehavioral::DB            qw(connect_db reset_database snapshot_db);
use SauronBehavioral::BindCollector qw(collect_bind_state);
use SauronBehavioral::Normalizer    qw(normalize_observation);
use SauronBehavioral::LegacyCGI;
use SauronBehavioral::RestAPI;
use SauronBehavioral::Comparator    qw(compare_observations);
use SauronBehavioral::Reporter      qw(write_reports);
use SauronBehavioral::Scenarios     qw(select_scenarios);

my $JSON = JSON::PP->new->utf8(1)->canonical(1)->pretty(1);

sub execute_scenario_on_path {
  my ($cfg, $scenario, $path_name) = @_;

  local $SauronBehavioral::Normalizer::START = time;
  my $dbname = ($path_name eq 'legacy') ? $cfg->{legacy_db} : $cfg->{api_db};

  # Restore isolated DB state before executing scenario
  my $static;
  eval { $static = reset_database($cfg, $dbname, $scenario->{extra_sql}); 1 } or do {
    my $err = $@;
    return {
      path        => $path_name,
      infra_error => "Database reset failed for $dbname: $err",
      steps       => [],
      db          => {},
      bind        => {},
    };
  };

  my $adapter = ($path_name eq 'legacy')
    ? SauronBehavioral::LegacyCGI->new(cfg => $cfg)
    : SauronBehavioral::RestAPI->new(cfg => $cfg);

  my @step_results;
  for my $step (@{$scenario->{steps}}) {
    my $res = eval { $adapter->execute_step($step) };
    if ($@) {
      return {
        path        => $path_name,
        infra_error => "Adapter exception in $path_name step '$step->{op}': $@",
        steps       => \@step_results,
        db          => {},
        bind        => {},
      };
    }
    $res->{op} = $step->{op};
    push @step_results, $res;
    last if ($res->{outcome} // '') eq 'infra_error' || ($res->{outcome} // '') eq 'unsupported';
  }

  # Snapshot DB BEFORE running `sauron --bind` (which updates servers.lastrun)
  my $db_snap = eval {
    my $dbh = connect_db($cfg, $dbname);
    my $s = snapshot_db($dbh);
    $dbh->disconnect;
    for my $table (keys %$static) {
      die "Unexpected write to fixture table $table\n" unless $JSON->encode($s->{$table}) eq $JSON->encode($static->{$table});
    }
    $s;
  };
  if ($@) {
    return {
      path        => $path_name,
      infra_error => "DB snapshot failed for $dbname: $@",
      steps       => \@step_results,
      db          => {},
      bind        => {},
    };
  }

  my $bind_snap = eval {
    collect_bind_state($cfg, $dbname, $scenario->{server} || $cfg->{default_server});
  };
  if ($@) {
    return {
      path        => $path_name,
      infra_error => "BIND collection failed for $dbname: $@",
      steps       => \@step_results,
      db          => $db_snap,
      bind        => {},
    };
  }

  my $obs = normalize_observation({
    steps => \@step_results,
    db    => $db_snap,
    bind  => $bind_snap,
  });
  $obs->{schema_version} = 2;
  $obs->{path} = $path_name;
  return $obs;
}

sub run_suite {
  my ($cfg) = @_;
  my $mode      = $cfg->{mode} || 'all';
  my $scenarios = select_scenarios($cfg->{scenarios});

  die "Unknown mode $mode\n" unless $mode =~ /^(?:all|golden_master|legacy_vs_rest_api)$/;
  my (%staged, $producer);
  if ($cfg->{update_golden}) {
    die "Snapshot staging requires golden_master mode and the complete plan\n" unless $mode eq 'golden_master' && !$cfg->{scenarios};
  } elsif ($mode ne 'legacy_vs_rest_api') {
    $producer = _read_json("$cfg->{expected_dir}/manifest.json");
    die "Invalid golden provenance\n" unless $producer->{schema_version} == 2 && $producer->{application_rev};
  }
  my @results;

  if (!@$scenarios) {
    push @results, {
      scenario_id           => '(scenario selection)',
      mode                  => 'scenario_selection',
      status                => 'FAIL',
      response_status       => 'NOT_RUNNING',
      database_status       => 'NOT_RUNNING',
      bind_status           => 'NOT_RUNNING',
      differences           => [],
      approved_deviations   => [],
      known_inconsistencies => [],
      reason                => 'No scenario matched BEHAVIORAL_SCENARIOS. Nothing was executed and no equivalence can be claimed.',
    };
    my $empty_summary = _build_summary('scenario_selection', $cfg->{git_rev}, $cfg->{git_rev}, \@results);
    write_reports($cfg->{report_dir}, $empty_summary);
    return $empty_summary;
  }

  SCENARIO: for my $sc (@$scenarios) {
    my $id = $sc->{id};

    my ($legacy_obs, $api_obs);
    if ($mode eq 'legacy_vs_rest_api' || $mode eq 'all' || $mode eq 'golden_master') {
      $legacy_obs = execute_scenario_on_path($cfg, $sc, 'legacy');
      $api_obs    = execute_scenario_on_path($cfg, $sc, 'rest_api');
    }

    if ($mode eq 'legacy_vs_rest_api' || $mode eq 'all') {
      push @results, compare_observations(
        scenario_id      => $id,
        mode             => 'legacy_vs_rest_api',
        scenario         => $sc,
        reference        => $legacy_obs,
        candidate        => $api_obs,
        apply_deviations => 1,
        strict_known     => $cfg->{strict_known},
      );
    }

    if ($mode eq 'golden_master' || $mode eq 'all') {
      for my $pair (['legacy', $legacy_obs], ['rest_api', $api_obs]) {
        my ($path_name, $obs) = @$pair;
        my $golden_file = "$cfg->{expected_dir}/${id}.${path_name}.json";

        if ($cfg->{update_golden}) {
          unless (eval { validate_observation($sc, $path_name, $obs); 1 }) {
            push @results, { scenario_id => "$id ($path_name)", mode => 'golden_master_update', status => 'FAIL',
              reason => "Capture aborted, no snapshots published: $@" };
            %staged = ();
            last SCENARIO;
          }
          $staged{"${id}.${path_name}.json"} = _strip_for_golden($obs);
          push @results, {
            scenario_id         => "${id} ($path_name)",
            mode                => 'golden_master_update',
            status              => 'PASS',
            response_status     => 'UPDATED',
            database_status     => 'UPDATED',
            bind_status         => 'UPDATED',
            differences         => [],
            approved_deviations => [],
            reason              => "Captured for review: ${id}.${path_name}.json",
          };
          next;
        }

        unless (-r $golden_file) {
          push @results, {
            scenario_id         => "${id} ($path_name)",
            mode                => 'golden_master',
            status              => 'FAIL',
            response_status     => 'MISSING_GOLDEN',
            database_status     => 'MISSING_GOLDEN',
            bind_status         => 'MISSING_GOLDEN',
            differences         => [{
              component => 'response',
              kind      => 'missing_golden_file',
              step      => 0,
              op        => 'golden',
              reference => $golden_file,
              candidate => '<missing>',
            }],
            approved_deviations => [],
            reason              => "Golden snapshot missing ($golden_file). Run update-golden.sh explicitly to approve.",
          };
          next;
        }

        my $expected = _read_json($golden_file);
        push @results, compare_observations(
          scenario_id      => "${id} ($path_name)",
          mode             => 'golden_master',
          scenario         => $sc,
          path             => $path_name,
          reference        => $expected,
          candidate        => _strip_for_golden($obs),
          apply_deviations => 0,
        );
      }
    }
  }

  if (%staged) {
    make_path($cfg->{report_dir});
    my $stage = tempdir('.capture-XXXXXXXX', DIR => $cfg->{report_dir}, CLEANUP => 1);
    _write_json("$stage/$_", $staged{$_}) for sort keys %staged;
    my @inputs;
    for my $dir (qw(bin lib docker fixtures t)) {
      find({ no_chdir => 1, wanted => sub { push @inputs, $_ if -f $_ } }, "$cfg->{base_dir}/$dir");
    }
    my $digest = Digest::SHA->new(256);
    for my $file (sort @inputs) {
      $digest->add(substr($file, length($cfg->{base_dir})), "\0", _digest($file));
    }
    _write_json("$stage/manifest.json", { schema_version => 2, application_rev => $cfg->{git_rev},
      harness_rev => $ENV{BEHAVIORAL_HARNESS_REV} || $cfg->{git_rev}, harness_sha256 => $digest->hexdigest, fixture_sha256 => _digest($cfg->{fixture_sql}),
      captured_at => strftime('%Y-%m-%dT%H:%M:%SZ', gmtime) });
    chmod 0755, $stage or die "Cannot make proposed captures readable: $!\n";
    rename $stage, "$cfg->{report_dir}/proposed" or die "Cannot publish proposed snapshot directory (use a fresh report directory): $!\n";
  }
  for my $r (@results) {
    $r->{reference_rev} = $r->{mode} eq 'golden_master' ? $producer->{application_rev} : $cfg->{git_rev};
  }
  my $summary = _build_summary($mode, $producer ? $producer->{application_rev} : $cfg->{git_rev}, $cfg->{git_rev}, \@results);
  write_reports($cfg->{report_dir}, $summary);
  return $summary;
}

sub capture_bundle {
  my ($cfg, $output_file, $paths) = @_;
  $paths ||= [qw(legacy rest_api)];
  my $scenarios = select_scenarios($cfg->{scenarios});

  my %bundle = (
    schema_version => 2,
    git_rev        => $cfg->{git_rev} || 'unknown',
    captured_at    => strftime('%Y-%m-%dT%H:%M:%SZ', gmtime),
    scenarios      => {},
  );

  my %seen;
  die "Invalid capture paths\n" unless @$paths && !grep { !/^(?:legacy|rest_api)$/ || $seen{$_}++ } @$paths;
  for my $sc (@$scenarios) {
    my $id = $sc->{id};
    for my $path_name (@$paths) {
      my $obs = execute_scenario_on_path($cfg, $sc, $path_name);
      validate_observation($sc, $path_name, $obs);
      $bundle{scenarios}{$id}{$path_name} = _strip_for_golden($obs);
    }
  }

  _write_json($output_file, \%bundle);
  return \%bundle;
}

sub compare_bundles {
  my ($ref_file, $cand_file, $report_dir) = @_;
  my $ref_bundle  = _read_json($ref_file);
  my $cand_bundle = _read_json($cand_file);

  my %all_ids = map { $_->{id} => $_ } @{select_scenarios($ENV{BEHAVIORAL_SCENARIOS})};
  for my $bundle ($ref_bundle, $cand_bundle) {
    die "Unsupported bundle schema_version\n" unless ($bundle->{schema_version} // 0) == 2;
    die "Missing bundle revision\n" unless $bundle->{git_rev};
    die "Missing bundle scenarios object\n" unless ref($bundle->{scenarios}) eq 'HASH';
    for my $id (keys %{$bundle->{scenarios}}) {
      die "Unexpected scenario '$id' in bundle\n" unless $all_ids{$id};
      die "Invalid path map for $id\n" unless ref($bundle->{scenarios}{$id}) eq 'HASH';
      die "Unexpected path for $id\n" if grep { !/^(?:legacy|rest_api)$/ } keys %{$bundle->{scenarios}{$id}};
    }
  }

  my @results;
  for my $id (sort keys %all_ids) {
    my $r_sc = $ref_bundle->{scenarios}{$id}  // {};
    my $c_sc = $cand_bundle->{scenarios}{$id} // {};
    for my $path_name (qw(legacy rest_api)) {
      my $r_obs = $r_sc->{$path_name};
      my $c_obs = $c_sc->{$path_name};

      if (!$r_obs || !$c_obs) {
        push @results, {
          scenario_id         => "${id} ($path_name)",
          mode                => 'cross_revision',
          status              => 'UNSUPPORTED',
          response_status     => 'UNSUPPORTED',
          database_status     => 'UNSUPPORTED',
          bind_status         => 'UNSUPPORTED',
          differences         => [],
          approved_deviations => [],
          reason              => (!$r_obs
            ? "Scenario '$id' ($path_name) not present in reference revision ($ref_bundle->{git_rev})"
            : "Scenario '$id' ($path_name) not present in candidate revision ($cand_bundle->{git_rev})"),
        };
        next;
      }

      push @results, compare_observations(
        scenario_id      => "${id} ($path_name)",
        mode             => 'cross_revision',
        scenario         => $all_ids{$id},
        path             => $path_name,
        reference        => $r_obs,
        candidate        => $c_obs,
        apply_deviations => 0,
      );
    }
  }

  my $summary = _build_summary(
    'cross_revision',
    $ref_bundle->{git_rev}  // 'unknown',
    $cand_bundle->{git_rev} // 'unknown',
    \@results,
  );
  write_reports($report_dir, $summary) if $report_dir;
  return $summary;
}

# Remove adapter-specific diagnostic text (HTML messages vs HTTP status codes)
# while preserving semantic step outcome (`ok`/`rejected`/`unsupported`),
# complete DB state, and complete BIND state.
sub _strip_for_golden {
  my ($obs) = @_;
  my @steps = map { +{
    op        => $_->{op},
    (exists($_->{http_status}) ? (http_status => $_->{http_status}) : ()),
    (exists($_->{response}) ? (response => $_->{response}) : ()),
    supported => $_->{supported} // 1,
    ok        => $_->{ok}        // 0,
    outcome   => $_->{outcome}   // 'rejected',
  } } @{$obs->{steps} // []};

  my %clean = (
    schema_version => $obs->{schema_version},
    steps => \@steps,
    db    => $obs->{db}   // {},
    bind  => $obs->{bind} // {},
  );
  $clean{infra_error} = $obs->{infra_error} if $obs->{infra_error};
  $clean{unsupported} = $obs->{unsupported} if $obs->{unsupported};
  return \%clean;
}

sub _build_summary {
  my ($mode, $ref_rev, $cand_rev, $results) = @_;
  my %counts = (
    total                         => scalar(@$results),
    pass                          => 0,
    pass_with_approved_deviations => 0,
    known_inconsistency           => 0,
    fail                          => 0,
    unsupported                   => 0,
    infra_error                   => 0,
  );

  for my $r (@$results) {
    my $st = $r->{status};
    if    ($st eq 'PASS')                          { $counts{pass}++; }
    elsif ($st eq 'PASS_WITH_APPROVED_DEVIATIONS') { $counts{pass_with_approved_deviations}++; }
    elsif ($st eq 'KNOWN_INCONSISTENCY')           { $counts{known_inconsistency}++; }
    elsif ($st eq 'UNSUPPORTED')                   { $counts{unsupported}++; }
    elsif ($st eq 'INFRA_ERROR')                   { $counts{infra_error}++; }
    else                                           { $counts{fail}++; }
  }

  return {
    mode          => $mode,
    reference_rev => $ref_rev,
    candidate_rev => $cand_rev,
    generated_at  => strftime('%Y-%m-%dT%H:%M:%SZ', gmtime),
    counts        => \%counts,
    results       => $results,
  };
}

sub _write_json {
  my ($file, $data) = @_;
  open(my $fh, '>:raw', $file) or die "Cannot write $file: $!\n";
  print $fh $JSON->encode($data) or die "Cannot write $file: $!\n";
  close($fh) or die "Cannot close $file: $!\n";
}

sub _digest {
  open(my $fh, '<:raw', $_[0]) or die "Cannot read $_[0]: $!\n";
  return Digest::SHA->new(256)->addfile($fh)->hexdigest;
}

sub _read_json {
  my ($file) = @_;
  open(my $fh, '<:raw', $file) or die "Cannot read $file: $!\n";
  local $/;
  my $raw = <$fh>;
  close($fh);
  return JSON::PP->new->utf8(1)->decode($raw);
}

1;
