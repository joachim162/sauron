package SauronBehavioral::Comparator;
use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(compare_observations);

use JSON::PP ();
use SauronBehavioral::Observation qw(validate_observation);
use SauronBehavioral::Deviations qw(
  match_approved_deviation
  match_known_inconsistency
);

my $JSON = JSON::PP->new->utf8(0)->canonical(1);

sub compare_observations {
  my (%args) = @_;
  my $scenario_id      = $args{scenario_id} or die "scenario_id required\n";
  my $mode             = $args{mode}        or die "mode required\n";
  my $ref              = $args{reference}   or die "reference required\n";
  my $cand             = $args{candidate}   or die "candidate required\n";
  my $apply_deviations = $args{apply_deviations} ? 1 : 0;
  my $strict_known     = $args{strict_known}     ? 1 : 0;

  # Detect unsupported scenarios (never treat unsupported as passing)
  if (_has_unsupported($ref) || _has_unsupported($cand)) {
    return {
      scenario_id          => $scenario_id,
      mode                 => $mode,
      status               => 'UNSUPPORTED',
      response_status      => 'UNSUPPORTED',
      database_status      => 'UNSUPPORTED',
      bind_status          => 'UNSUPPORTED',
      differences          => [],
      approved_deviations  => [],
      known_inconsistencies => [],
      reason               => _unsupported_reason($ref, $cand),
    };
  }

  # Detect infrastructure errors
  if (_has_infra_error($ref) || _has_infra_error($cand)) {
    return {
      scenario_id          => $scenario_id,
      mode                 => $mode,
      status               => 'INFRA_ERROR',
      response_status      => 'INFRA_ERROR',
      database_status      => 'SKIPPED',
      bind_status          => 'SKIPPED',
      differences          => [],
      approved_deviations  => [],
      known_inconsistencies => [],
      reason               => _infra_error_reason($ref, $cand),
    };
  }

  my $sc = $args{scenario} or die "scenario plan required\n";
  my $path = $args{path};
  my @invalid;
  for my $side (['reference', $path // 'legacy', $ref], ['candidate', $path // 'rest_api', $cand]) {
    eval { validate_observation($sc, $side->[1], $side->[2]); 1 } or push @invalid, "$side->[0]: $@";
  }
  if (@invalid) {
    return { scenario_id => $scenario_id, mode => $mode, status => 'FAIL', reason => join('; ', @invalid),
      response_status => 'NOT_COMPARED', database_status => 'NOT_COMPARED', bind_status => 'NOT_COMPARED' };
  }
  my @raw_diffs;
  push @raw_diffs, _compare_steps($ref->{steps}, $cand->{steps}, $path);
  push @raw_diffs, _compare_db($ref->{db} // {}, $cand->{db} // {});
  push @raw_diffs, _compare_bind($ref->{bind} // {}, $cand->{bind} // {});

  my (@unexpected, @approved, @known);
  for my $d (@raw_diffs) {
    if ($apply_deviations) {
      if (my $matched = match_approved_deviation($scenario_id, $d)) {
        push @approved, { %$d, deviation_id => $matched->{id}, reason => $matched->{reason} };
        next;
      }
      if (!$strict_known) {
        if (my $known = match_known_inconsistency($scenario_id, $d)) {
          push @known, { %$d, inconsistency_id => $known->{id}, reason => $known->{reason} };
          next;
        }
      }
    }
    push @unexpected, $d;
  }

  my $resp_status = _component_status('response', \@unexpected, \@known, \@approved);
  my $db_status   = _component_status('database', \@unexpected, \@known, \@approved);
  my $bind_status = _component_status('bind',     \@unexpected, \@known, \@approved);

  my $status = @unexpected ? 'FAIL'
             : @known      ? 'KNOWN_INCONSISTENCY'
             : @approved   ? 'PASS_WITH_APPROVED_DEVIATIONS'
             :               'PASS';

  return {
    scenario_id           => $scenario_id,
    mode                  => $mode,
    status                => $status,
    response_status       => $resp_status,
    database_status       => $db_status,
    bind_status           => $bind_status,
    differences           => \@unexpected,
    approved_deviations   => \@approved,
    known_inconsistencies => \@known,
  };
}

sub _component_status {
  my ($comp, $unexpected, $known, $approved) = @_;
  return 'DIFFERENT'           if grep { $_->{component} eq $comp } @$unexpected;
  return 'KNOWN_INCONSISTENCY' if grep { $_->{component} eq $comp } @$known;
  return 'APPROVED_DEVIATION'  if grep { $_->{component} eq $comp } @$approved;
  return 'EQUIVALENT';
}

sub _has_unsupported {
  my ($obs) = @_;
  return 1 if $obs->{unsupported};
  for my $s (@{$obs->{steps} // []}) {
    return 1 if defined $s->{supported} && !$s->{supported};
    return 1 if ($s->{outcome} // '') eq 'unsupported';
  }
  return 0;
}

sub _unsupported_reason {
  my ($ref, $cand) = @_;
  my @r;
  push @r, "reference: $ref->{unsupported}"  if $ref->{unsupported};
  push @r, "candidate: $cand->{unsupported}" if $cand->{unsupported};
  for my $pair (['reference', $ref], ['candidate', $cand]) {
    for my $s (@{$pair->[1]{steps} // []}) {
      push @r, "$pair->[0]: " . ($s->{reason} // 'unsupported operation')
        if ($s->{outcome} // '') eq 'unsupported' || (defined $s->{supported} && !$s->{supported});
    }
  }
  return join('; ', @r) || 'Scenario unsupported on one or both targets';
}

sub _has_infra_error {
  my ($obs) = @_;
  return 1 if $obs->{infra_error};
  for my $s (@{$obs->{steps} // []}) {
    return 1 if ($s->{outcome} // '') eq 'infra_error';
  }
  return 0;
}

sub _infra_error_reason {
  my ($ref, $cand) = @_;
  my @r;
  push @r, "reference: $ref->{infra_error}"  if $ref->{infra_error};
  push @r, "candidate: $cand->{infra_error}" if $cand->{infra_error};
  for my $pair (['reference', $ref], ['candidate', $cand]) {
    for my $s (@{$pair->[1]{steps} // []}) {
      push @r, "$pair->[0] step '$s->{op}': " . join('; ', @{$s->{errors} // []})
        if ($s->{outcome} // '') eq 'infra_error';
    }
  }
  return join('; ', @r) || 'Infrastructure failure during execution';
}

# ---------------------------------------------------------------------------
# Operation outcome comparison
# ---------------------------------------------------------------------------

sub _compare_steps {
  my ($ref_steps, $cand_steps, $historical) = @_;
  my @diffs;

  my $max = @$ref_steps > @$cand_steps ? @$ref_steps : @$cand_steps;
  for my $i (0 .. $max - 1) {
    my $rs = $ref_steps->[$i];
    my $cs = $cand_steps->[$i];
    my $step_num = $i + 1;

    if (!$rs || !$cs) {
      push @diffs, {
        component => 'response',
        kind      => 'step_count_mismatch',
        step      => $step_num,
        reference => $rs ? $rs->{outcome} : '<missing>',
        candidate => $cs ? $cs->{outcome} : '<missing>',
      };
      next;
    }

    for my $field ('op', ($historical ? qw(http_status response) : ())) {
      next if $JSON->encode($rs->{$field}) eq $JSON->encode($cs->{$field});
      push @diffs, { component => 'response', kind => 'step_field_changed', field => $field,
        step => $step_num, op => $rs->{op}, reference => $rs->{$field}, candidate => $cs->{$field} };
    }
    my $r_out = $rs->{outcome} // ($rs->{ok} ? 'ok' : 'rejected');
    my $c_out = $cs->{outcome} // ($cs->{ok} ? 'ok' : 'rejected');
    if ($r_out ne $c_out) {
      push @diffs, {
        component => 'response',
        kind      => 'outcome_mismatch',
        step      => $step_num,
        op        => $rs->{op} // $cs->{op} // '',
        reference => $r_out . (@{$rs->{errors} // []} ? ' (' . join('; ', @{$rs->{errors}}) . ')' : ''),
        candidate => $c_out . (@{$cs->{errors} // []} ? ' (' . join('; ', @{$cs->{errors}}) . ')' : ''),
      };
    }
  }

  return @diffs;
}

# ---------------------------------------------------------------------------
# Structured DB comparison
# ---------------------------------------------------------------------------

sub _compare_db {
  my ($ref_db, $cand_db) = @_;
  my @diffs;

  my %all_tables = map { $_ => 1 } (keys %$ref_db, keys %$cand_db);
  for my $table (sort keys %all_tables) {
    if (!exists $ref_db->{$table} || !exists $cand_db->{$table}) {
      push @diffs, { component => 'database', kind => 'missing_table', table => $table,
        reference => exists($ref_db->{$table}) ? 'present' : 'missing', candidate => exists($cand_db->{$table}) ? 'present' : 'missing' };
      next;
    }
    my $r_rows = $ref_db->{$table}  // [];
    my $c_rows = $cand_db->{$table} // [];

    my $use_id = (@$r_rows && exists $r_rows->[0]{id})
              || (@$c_rows && exists $c_rows->[0]{id});

    if ($use_id) {
      my %r_by_id = map { $_->{id} => $_ } @$r_rows;
      my %c_by_id = map { $_->{id} => $_ } @$c_rows;
      my %all_ids = map { $_ => 1 } (keys %r_by_id, keys %c_by_id);

      for my $id (sort { $a <=> $b } keys %all_ids) {
        my $rr = $r_by_id{$id};
        my $cr = $c_by_id{$id};

        if ($rr && !$cr) {
          push @diffs, {
            component => 'database',
            kind      => 'row_removed',
            table     => $table,
            row_id    => $id,
            reference => $rr,
            candidate => undef,
          };
        } elsif (!$rr && $cr) {
          push @diffs, {
            component => 'database',
            kind      => 'row_added',
            table     => $table,
            row_id    => $id,
            reference => undef,
            candidate => $cr,
          };
        } else {
          my %cols = map { $_ => 1 } (keys %$rr, keys %$cr);
          for my $col (sort keys %cols) {
            if (!exists $rr->{$col} || !exists $cr->{$col} || !_eq_val($rr->{$col}, $cr->{$col})) {
              push @diffs, {
                component => 'database',
                kind      => 'field_changed',
                table     => $table,
                row_id    => $id,
                field     => $col,
                reference => exists $rr->{$col} ? $rr->{$col} : '<missing column>',
                candidate => exists $cr->{$col} ? $cr->{$col} : '<missing column>',
              };
            }
          }
        }
      }
    } else {
      my $r_enc = $JSON->encode($r_rows);
      my $c_enc = $JSON->encode($c_rows);
      if ($r_enc ne $c_enc) {
        push @diffs, {
          component => 'database',
          kind      => 'table_rows_changed',
          table     => $table,
          reference => $r_rows,
          candidate => $c_rows,
        };
      }
    }
  }

  return @diffs;
}

# ---------------------------------------------------------------------------
# BIND configuration & zone comparison
# ---------------------------------------------------------------------------

sub _compare_bind {
  my ($ref_b, $cand_b) = @_;
  my @diffs;

  for my $k (qw(generator_ok checkconf_ok)) {
    if (!_eq_val($ref_b->{$k}, $cand_b->{$k})) {
      push @diffs, {
        component => 'bind',
        kind      => "bind_$k",
        field     => $k,
        reference => $ref_b->{$k},
        candidate => $cand_b->{$k},
      };
    }
  }

  # File list comparison (detects missing or unexpected generated files)
  my %r_files = map { $_ => 1 } @{$ref_b->{files}  // []};
  my %c_files = map { $_ => 1 } @{$cand_b->{files} // []};
  for my $f (sort keys %r_files) {
    push @diffs, {
      component => 'bind',
      kind      => 'file_missing',
      file      => $f,
      reference => $f,
      candidate => undef,
    } unless $c_files{$f};
  }
  for my $f (sort keys %c_files) {
    push @diffs, {
      component => 'bind',
      kind      => 'file_unexpected',
      file      => $f,
      reference => undef,
      candidate => $f,
    } unless $r_files{$f};
  }

  for my $f (sort keys %{$ref_b->{other_sha256}}) {
    next unless $c_files{$f};
    next if _eq_val($ref_b->{other_sha256}{$f}, $cand_b->{other_sha256}{$f});
    push @diffs, { component => 'bind', kind => 'content_changed', file => $f, field => 'sha256',
      reference => $ref_b->{other_sha256}{$f}, candidate => $cand_b->{other_sha256}{$f} };
  }

  # named.conf exact ordered comparison (ACL/directive ordering matters in BIND!)
  my $r_conf = $ref_b->{named_conf}  // [];
  my $c_conf = $cand_b->{named_conf} // [];
  if ($JSON->encode($r_conf) ne $JSON->encode($c_conf)) {
    push @diffs, _diff_named_conf($r_conf, $c_conf);
  }

  # Per-zone comparison (checkzone status, $TTL, SOA, and every RR with TTL)
  my $r_zones = $ref_b->{zones}  // {};
  my $c_zones = $cand_b->{zones} // {};
  my %all_zones = map { $_ => 1 } (keys %$r_zones, keys %$c_zones);

  for my $zfile (sort keys %all_zones) {
    my $rz = $r_zones->{$zfile};
    my $cz = $c_zones->{$zfile};
    next unless $rz && $cz; # already flagged in file_missing/file_unexpected

    for my $k (qw(checkzone_ok default_ttl origin)) {
      if (!_eq_val($rz->{$k}, $cz->{$k})) {
        push @diffs, {
          component => 'bind',
          kind      => "zone_$k",
          file      => $zfile,
          field     => $k,
          reference => $rz->{$k},
          candidate => $cz->{$k},
        };
      }
    }

    # SOA comparison
    my $r_soa = $rz->{soa} // {};
    my $c_soa = $cz->{soa} // {};
    my %soa_keys = map { $_ => 1 } (keys %$r_soa, keys %$c_soa);
    for my $sk (sort keys %soa_keys) {
      if (!_eq_val($r_soa->{$sk}, $c_soa->{$sk})) {
        push @diffs, {
          component => 'bind',
          kind      => 'zone_soa_changed',
          file      => $zfile,
          field     => "SOA.$sk",
          reference => $r_soa->{$sk},
          candidate => $c_soa->{$sk},
        };
      }
    }

    # Resource record comparison (keyed by owner+type+rdata so TTL changes
    # surface explicitly as TTL differences!)
    push @diffs, _diff_zone_records($zfile, $rz->{records} // [], $cz->{records} // []);
  }

  return @diffs;
}

sub _diff_named_conf {
  my ($r_lines, $c_lines) = @_;
  my @diffs;
  my $max = @$r_lines > @$c_lines ? @$r_lines : @$c_lines;
  for my $i (0 .. $max - 1) {
    my $rl = $r_lines->[$i];
    my $cl = $c_lines->[$i];
    if (!_eq_val($rl, $cl)) {
      push @diffs, {
        component => 'bind',
        kind      => 'named_conf_line_diff',
        file      => 'named.conf',
        line      => $i + 1,
        reference => $rl,
        candidate => $cl,
      };
      last if @diffs >= 15; # cap noise while keeping report actionable
    }
  }
  return @diffs;
}

sub _diff_zone_records {
  my ($zfile, $r_recs, $c_recs) = @_;
  my @diffs;

  my (%r_map, %c_map);
  for my $rec (@$r_recs) {
    my $key = join('|', $rec->{owner}, $rec->{class}, $rec->{type}, $rec->{rdata});
    push @{$r_map{$key}}, $rec->{ttl};
  }
  for my $rec (@$c_recs) {
    my $key = join('|', $rec->{owner}, $rec->{class}, $rec->{type}, $rec->{rdata});
    push @{$c_map{$key}}, $rec->{ttl};
  }

  my %all_keys = map { $_ => 1 } (keys %r_map, keys %c_map);
  for my $key (sort keys %all_keys) {
    my ($owner, $class, $type, $rdata) = split(/\|/, $key, 4);
    my $r_ttls = $r_map{$key};
    my $c_ttls = $c_map{$key};

    if ($r_ttls && !$c_ttls) {
      push @diffs, {
        component => 'bind',
        kind      => 'record_missing',
        file      => $zfile,
        record    => "$owner $r_ttls->[0] $class $type $rdata",
        reference => "$owner $r_ttls->[0] $class $type $rdata",
        candidate => undef,
      };
    } elsif (!$r_ttls && $c_ttls) {
      push @diffs, {
        component => 'bind',
        kind      => 'record_unexpected',
        file      => $zfile,
        record    => "$owner $c_ttls->[0] $class $type $rdata",
        reference => undef,
        candidate => "$owner $c_ttls->[0] $class $type $rdata",
      };
    } elsif ($JSON->encode($r_ttls) ne $JSON->encode($c_ttls)) {
      push @diffs, {
        component => 'bind',
        kind      => 'record_ttl_changed',
        file      => $zfile,
        record    => "$owner $class $type $rdata",
        field     => 'ttl',
        reference => join(',', @$r_ttls),
        candidate => join(',', @$c_ttls),
      };
    }
  }

  return @diffs;
}

sub _eq_val {
  my ($a, $b) = @_;
  return 1 if !defined $a && !defined $b;
  return 0 if !defined $a || !defined $b;
  return "$a" eq "$b";
}

1;
