#!/usr/bin/perl
use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../lib";

use Getopt::Long qw(GetOptions);
use SauronBehavioral::Config qw(load_behavioral_config);
use SauronBehavioral::Runner qw(capture_bundle);

my $output = $ENV{BEHAVIORAL_CAPTURE_FILE} || '/reports/bundle.json';
my $rev    = $ENV{BEHAVIORAL_GIT_REV}      || 'unknown';
my $paths  = 'legacy,rest_api';

GetOptions(
  'output=s' => \$output,
  'rev=s'    => \$rev,
  'paths=s'  => \$paths,
) or die "Usage: $0 --output FILE --rev REV [--paths legacy,rest_api]\n";

my @path_list = grep { length } split(/\s*,\s*/, $paths);
my $cfg = load_behavioral_config(git_rev => $rev);
capture_bundle($cfg, $output, \@path_list);
print "Captured behavioral bundle ($rev) -> $output\n";
