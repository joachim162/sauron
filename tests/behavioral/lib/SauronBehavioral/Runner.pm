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

  my $dbname = ($path_name eq 'legacy') ? $cfg->{legacy_db} : $cfg->{api_db};

  # Restore isolated DB state before executing scenario
  eval { reset_database($cfg, $dbname, $scenario->{extra_sql}); 1 } or do {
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
  $obs->{path} = $path_name;
  return $obs;
}

sub run_suite {
  my ($cfg) = @_;
  my $mode      = $cfg->{mode} || 'all';
  my $scenarios = select_scenarios($cfg->{scenarios});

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

  for my $sc (@$scenarios) {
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
          make_path($cfg->{expected_dir}) unless -d $cfg->{expected_dir};
          _write_json($golden_file, _strip_for_golden($obs));
          push @results, {
            scenario_id         => "${id} ($path_name)",
            mode                => 'golden_master_update',
            status              => 'PASS',
            response_status     => 'UPDATED',
            database_status     => 'UPDATED',
            bind_status         => 'UPDATED',
            differences         => [],
            approved_deviations => [],
            reason              => "Explicitly updated golden snapshot: $golden_file",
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
          reference        => $expected,
          candidate        => _strip_for_golden($obs),
          apply_deviations => 0,
        );
      }
    }
  }

  my $summary = _build_summary($mode, $cfg->{git_rev}, $cfg->{git_rev}, \@results);
  write_reports($cfg->{report_dir}, $summary);
  return $summary;
}

sub capture_bundle {
  my ($cfg, $output_file, $paths) = @_;
  $paths ||= [qw(legacy rest_api)];
  my $scenarios = select_scenarios($cfg->{scenarios});

  my %bundle = (
    schema_version => 1,
    git_rev        => $cfg->{git_rev} || 'unknown',
    captured_at    => strftime('%Y-%m-%dT%H:%M:%SZ', gmtime),
    scenarios      => {},
  );

  for my $sc (@$scenarios) {
    my $id = $sc->{id};
    for my $path_name (@$paths) {
      my $obs = execute_scenario_on_path($cfg, $sc, $path_name);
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

  my %all_ids = map { $_ => 1 } (
    keys %{$ref_bundle->{scenarios}  // {}},
    keys %{$cand_bundle->{scenarios} // {}},
  );

  my @results;
  for my $id (sort keys %all_ids) {
    my $r_sc = $ref_bundle->{scenarios}{$id}  // {};
    my $c_sc = $cand_bundle->{scenarios}{$id} // {};
    my %paths = map { $_ => 1 } (keys %$r_sc, keys %$c_sc);

    for my $path_name (sort keys %paths) {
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
    supported => $_->{supported} // 1,
    ok        => $_->{ok}        // 0,
    outcome   => $_->{outcome}   // 'rejected',
  } } @{$obs->{steps} // []};

  my %clean = (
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
  print $fh $JSON->encode($data);
  close($fh);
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
