#!/usr/bin/perl
use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../lib";

use Test::More;
use SauronBehavioral::Config   qw(load_behavioral_config);
use SauronBehavioral::Runner   qw(run_suite);
use SauronBehavioral::Reporter qw(format_result_text);

my $cfg     = load_behavioral_config();
my $summary = run_suite($cfg);
my $results = $summary->{results};

plan tests => scalar(@$results) + 1;

ok(scalar(@$results) > 0, "Executed behavioral scenarios (mode=$summary->{mode})");

for my $r (@$results) {
  my $label = "[$r->{mode}] $r->{scenario_id}";
  my $st    = $r->{status};

  if ($st eq 'PASS') {
    pass($label);
  } elsif ($st eq 'PASS_WITH_APPROVED_DEVIATIONS') {
    pass("$label (approved deviations: " . scalar(@{$r->{approved_deviations}}) . ")");
    note(format_result_text($r, $summary));
  } elsif ($st eq 'KNOWN_INCONSISTENCY') {
    local our $TODO = 'Pre-existing unapproved Legacy-vs-API inconsistency (set BEHAVIORAL_STRICT_KNOWN=1 to fail)';
    fail("$label [KNOWN_INCONSISTENCY]");
    note(format_result_text($r, $summary));
  } elsif ($st eq 'UNSUPPORTED') {
    fail("$label [UNSUPPORTED - not counted as equivalent]");
    diag(format_result_text($r, $summary));
  } else {
    fail("$label [$st]");
    diag(format_result_text($r, $summary));
  }
}
