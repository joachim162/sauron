use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use File::Temp qw(tempdir);
use SauronBehavioral::BindCollector;

my $tmp = tempdir(CLEANUP => 1);
local $ENV{BEHAVIORAL_REPORT_DIR} = "$tmp/reports";
local $ENV{BEHAVIORAL_EXPECTED_DIR} = "$tmp/approved";
local $ENV{BEHAVIORAL_SCENARIOS} = 'net_create_subnet';
local $ENV{BEHAVIORAL_MODE} = 'legacy_vs_rest_api';
local $ENV{BEHAVIORAL_UPDATE_GOLDEN} = 0;
{
  local $ENV{SAURON_BIN} = '/bin/true';
  my ($rc, $msg) = SauronBehavioral::BindCollector::_exec_capture($^X, "$FindBin::Bin/behavioral.t");
  isnt($rc, 0, 'differential-only fails if both generators emit nothing');
  like($msg, qr/Missing generated named\.conf/, 'missing output diagnostic');
}
{
  local $ENV{SAURON_DB_PORT} = 1;
  local $ENV{BEHAVIORAL_MODE} = 'golden_master';
  local $ENV{BEHAVIORAL_UPDATE_GOLDEN} = 1;
  local $ENV{BEHAVIORAL_SCENARIOS} = '';
  my ($rc, $msg) = SauronBehavioral::BindCollector::_exec_capture($^X, "$FindBin::Bin/behavioral.t");
  isnt($rc, 0, 'failed golden capture exits nonzero');
  like($msg, qr/Database reset failed/, 'failed capture identifies the prerequisite');
  ok(!-e "$tmp/approved" && !-e "$tmp/reports/proposed", 'no partial approval or proposal');
}
{
  local $ENV{BEHAVIORAL_SCENARIOS} = 'unknown';
  my ($rc, $msg) = SauronBehavioral::BindCollector::_exec_capture($^X, "$FindBin::Bin/../bin/capture-bundle.pl", '--output', "$tmp/empty");
  isnt($rc, 0, 'unmatched capture selector exits nonzero');
  like($msg, qr/Unknown scenario selector.*unknown/, 'bad selector reported');
  ok(!-e "$tmp/empty", 'no empty bundle published');
}
done_testing;
