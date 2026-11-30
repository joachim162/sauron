package SauronBehavioral::Reporter;
use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(
  format_result_text
  write_reports
);

use File::Path qw(make_path);
use IO::Handle;
use JSON::PP ();

my $JSON = JSON::PP->new->utf8(1)->canonical(1)->pretty(1);

sub format_result_text {
  my ($res, $meta) = @_;
  $meta //= {};

  my @out;
  push @out, "Scenario: $res->{scenario_id}";
  push @out, "Mode:     $res->{mode}";
  if ($meta->{reference_rev} || $meta->{candidate_rev}) {
    push @out, "Reference revision: " . ($res->{reference_rev} // $meta->{reference_rev} // 'n/a');
    push @out, "Candidate revision: " . ($meta->{candidate_rev} // 'n/a');
  }
  push @out, "";
  push @out, sprintf("Operation response: %s", $res->{response_status} // 'N/A');
  push @out, sprintf("Database state:     %s", $res->{database_status} // 'N/A');
  push @out, sprintf("BIND configuration: %s", $res->{bind_status}     // 'N/A');

  if ($res->{reason}) {
    push @out, "";
    push @out, "Detail: $res->{reason}";
  }

  if (@{$res->{differences} // []}) {
    my @resp_d = grep { $_->{component} eq 'response' } @{$res->{differences}};
    my @db_d   = grep { $_->{component} eq 'database' } @{$res->{differences}};
    my @bind_d = grep { $_->{component} eq 'bind'     } @{$res->{differences}};

    if (@resp_d) {
      push @out, "";
      push @out, "Operation response differences:";
      for my $d (@resp_d) {
        push @out, sprintf("  Step %s (%s): reference=%s | candidate=%s",
          $d->{step} // '?', $d->{op} // $d->{kind},
          _fmt($d->{reference}), _fmt($d->{candidate}));
      }
    }

    if (@db_d) {
      push @out, "";
      push @out, "Database differences:";
      for my $d (@db_d) {
        push @out, _format_db_diff($d);
      }
    }

    if (@bind_d) {
      push @out, "";
      push @out, "BIND differences:";
      for my $d (@bind_d) {
        push @out, _format_bind_diff($d);
      }
    }
  }

  if (@{$res->{approved_deviations} // []}) {
    push @out, "";
    push @out, "Approved deviations:";
    for my $a (@{$res->{approved_deviations}}) {
      push @out, sprintf("  [%s] %s (%s): %s",
        $a->{deviation_id}, $a->{table} // $a->{file} // $a->{component},
        $a->{kind}, $a->{reason});
    }
  }

  if (@{$res->{known_inconsistencies} // []}) {
    push @out, "";
    push @out, "Known pre-existing inconsistencies (unapproved):";
    for my $k (@{$res->{known_inconsistencies}}) {
      push @out, sprintf("  [%s] %s (%s): %s",
        $k->{inconsistency_id}, $k->{table} // $k->{file} // $k->{component},
        $k->{kind}, $k->{reason});
    }
  }

  push @out, "";
  push @out, "Result: $res->{status}";
  return join("\n", @out) . "\n";
}

sub write_reports {
  my ($report_dir, $run_summary) = @_;
  use autodie qw(open close);
  die "Missing report directory\n" unless defined $report_dir && length $report_dir;
  make_path($report_dir) unless -d $report_dir;

  # 1. Machine-readable JSON report
  {
    open(my $jf, '>:raw', "$report_dir/report.json");
    unless (print {$jf} $JSON->encode($run_summary)) {
      my $error = $!;
      eval { close($jf) };
      die "Cannot write $report_dir/report.json: $error\n";
    }
    close($jf);
  }

  # 2. Human-readable summary report
  {
    open(my $tf, '>:encoding(UTF-8)', "$report_dir/report.txt");
    print $tf "=== Sauron Behavioral Regression Report ===\n";
    print $tf "Mode:               $run_summary->{mode}\n";
    print $tf "Reference revision: " . ($run_summary->{reference_rev} // 'n/a') . "\n";
    print $tf "Candidate revision: " . ($run_summary->{candidate_rev} // 'n/a') . "\n";
    print $tf "Generated at (UTC): $run_summary->{generated_at}\n";
    print $tf sprintf("Summary: total=%d pass=%d approved=%d known=%d fail=%d unsupported=%d infra=%d\n\n",
      $run_summary->{counts}{total},
      $run_summary->{counts}{pass},
      $run_summary->{counts}{pass_with_approved_deviations},
      $run_summary->{counts}{known_inconsistency} // 0,
      $run_summary->{counts}{fail},
      $run_summary->{counts}{unsupported},
      $run_summary->{counts}{infra_error});

    for my $r (@{$run_summary->{results}}) {
      print $tf ("-" x 72) . "\n";
      print $tf format_result_text($r, $run_summary);
    }
    die "Cannot write $report_dir/report.txt: $!\n" if $tf->error;
    close($tf);
  }

  # 3. JUnit XML report
  {
    open(my $xf, '>:encoding(UTF-8)', "$report_dir/junit.xml");
    my $results = $run_summary->{results};
    my $total   = scalar(@$results);
    my $fails   = $run_summary->{counts}{fail} + $run_summary->{counts}{infra_error} + $run_summary->{counts}{unsupported};
    my $skips   = $run_summary->{counts}{known_inconsistency};

    print $xf qq{<?xml version="1.0" encoding="UTF-8"?>\n};
    print $xf sprintf(
      qq{<testsuite name="sauron-behavioral-%s" tests="%d" failures="%d" skipped="%d">\n},
      _xml_esc($run_summary->{mode}), $total, $fails, $skips
    );
    for my $r (@$results) {
      my $name = _xml_esc("$r->{mode}::$r->{scenario_id}");
      print $xf qq{  <testcase classname="SauronBehavioral" name="$name">\n};
      if ($r->{status} =~ /^(FAIL|INFRA_ERROR|UNSUPPORTED)$/) {
        my $msg = _xml_esc($r->{status});
        my $txt = _xml_esc(format_result_text($r, $run_summary));
        print $xf qq{    <failure message="$msg">$txt</failure>\n};
      } elsif ($r->{status} eq 'KNOWN_INCONSISTENCY') {
        my $msg = _xml_esc(format_result_text($r, $run_summary));
        print $xf qq{    <skipped message="$msg"/>\n};
      }
      print $xf qq{  </testcase>\n};
    }
    print $xf "</testsuite>\n";
    die "Cannot write $report_dir/junit.xml: $!\n" if $xf->error;
    close($xf);
  }

  for (qw(report.json report.txt junit.xml)) { die "Empty report: $report_dir/$_\n" unless -s "$report_dir/$_" }
  return 1;
}

sub _format_db_diff {
  my ($d) = @_;
  if ($d->{kind} eq 'field_changed') {
    return sprintf("  Table: %s (id=%s)\n    Field: %s\n    Reference: %s\n    Candidate: %s",
      $d->{table}, $d->{row_id} // '?', $d->{field},
      _fmt($d->{reference}), _fmt($d->{candidate}));
  }
  if ($d->{kind} eq 'row_added') {
    return sprintf("  Table: %s (id=%s) ROW ADDED in candidate:\n    %s",
      $d->{table}, $d->{row_id} // '?', _fmt($d->{candidate}));
  }
  if ($d->{kind} eq 'row_removed') {
    return sprintf("  Table: %s (id=%s) ROW MISSING in candidate:\n    %s",
      $d->{table}, $d->{row_id} // '?', _fmt($d->{reference}));
  }
  return sprintf("  Table: %s (%s)\n    Reference: %s\n    Candidate: %s",
    $d->{table} // '?', $d->{kind}, _fmt($d->{reference}), _fmt($d->{candidate}));
}

sub _format_bind_diff {
  my ($d) = @_;
  if ($d->{kind} eq 'record_ttl_changed') {
    return sprintf("  File: %s\n    Record: %s\n    Reference TTL: %s\n    Candidate TTL: %s",
      $d->{file}, $d->{record}, _fmt($d->{reference}), _fmt($d->{candidate}));
  }
  if ($d->{kind} eq 'record_missing') {
    return sprintf("  File: %s\n    Missing record: %s", $d->{file}, $d->{record});
  }
  if ($d->{kind} eq 'record_unexpected') {
    return sprintf("  File: %s\n    Unexpected record: %s", $d->{file}, $d->{record});
  }
  if ($d->{kind} eq 'named_conf_line_diff') {
    return sprintf("  File: named.conf (line %d)\n    Reference: %s\n    Candidate: %s",
      $d->{line}, _fmt($d->{reference}), _fmt($d->{candidate}));
  }
  return sprintf("  File: %s (%s %s)\n    Reference: %s\n    Candidate: %s",
    $d->{file} // 'named.conf', $d->{kind}, $d->{field} // '',
    _fmt($d->{reference}), _fmt($d->{candidate}));
}

sub _fmt {
  my ($v) = @_;
  return '<undef>' unless defined $v;
  return JSON::PP->new->utf8(0)->canonical(1)->encode($v) if ref $v;
  return $v;
}

sub _xml_esc {
  my ($s) = @_;
  $s //= '';
  $s =~ s/&/&amp;/g;
  $s =~ s/</&lt;/g;
  $s =~ s/>/&gt;/g;
  $s =~ s/"/&quot;/g;
  $s =~ s/'/&apos;/g;
  return $s;
}

1;
