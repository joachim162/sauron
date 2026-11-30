#!/usr/bin/perl
use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../lib";

use Getopt::Long qw(GetOptions);
use SauronBehavioral::Runner   qw(compare_bundles);
use SauronBehavioral::Reporter qw(format_result_text);

my ($ref_file, $cand_file, $report_dir);
GetOptions(
  'reference=s'  => \$ref_file,
  'candidate=s'  => \$cand_file,
  'report-dir=s' => \$report_dir,
) or die "Usage: $0 --reference REF.json --candidate CAND.json [--report-dir DIR]\n";

die "--reference and --candidate are required\n" unless $ref_file && $cand_file;

my $summary = compare_bundles($ref_file, $cand_file, $report_dir);

print "=== Cross-Revision Behavioral Comparison ===\n";
print "Reference revision: $summary->{reference_rev}\n";
print "Candidate revision: $summary->{candidate_rev}\n";
printf("Summary: total=%d pass=%d fail=%d unsupported=%d infra=%d\n\n",
  $summary->{counts}{total},
  $summary->{counts}{pass},
  $summary->{counts}{fail},
  $summary->{counts}{unsupported},
  $summary->{counts}{infra_error});

for my $r (@{$summary->{results}}) {
  next if $r->{status} eq 'PASS';
  print '-' x 72, "\n";
  print format_result_text($r, $summary);
}

exit 1 unless $summary->{counts}{total} && $summary->{counts}{pass} == $summary->{counts}{total};
exit 0;
