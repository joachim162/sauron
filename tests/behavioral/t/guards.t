use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP;
use SauronBehavioral::Config qw(load_behavioral_config);
use SauronBehavioral::Scenarios qw(select_scenarios);
use SauronBehavioral::BindCollector qw(collect_bind_state);
use SauronBehavioral::Deviations qw(match_approved_deviation);
use SauronBehavioral::Reporter qw(write_reports);

my $tmp = tempdir(CLEANUP => 1);
my $cli = "$FindBin::Bin/../bin/compare-bundles.pl";
my $id = 'net_create_subnet';
local $ENV{BEHAVIORAL_SCENARIOS} = $id;
sub compare_exit {
  my ($ref, $cand) = @_;
  for my $side (['input', $ref], ['output', $cand // $ref]) {
    open(my $fh, '>', "$tmp/$side->[0]") or die $!;
    print $fh encode_json($side->[1]);
    close $fh or die $!;
  }
  return SauronBehavioral::BindCollector::_exec_capture($^X, $cli, '--reference', "$tmp/input", '--candidate', "$tmp/output");
}
my $bundle = { schema_version => 3, git_rev => 'test', scenarios => {} };
my ($empty, $diag) = compare_exit($bundle);
isnt($empty, 0, 'empty coverage cannot pass');
like($diag, qr/$id.*not present/, 'missing required scenario named in diagnostic');
my $expected = load_behavioral_config()->{expected_dir};
for my $path (qw(legacy rest_api)) {
  open(my $fh, '<:raw', "$expected/$id.$path.json") or die $!;
  local $/;
  $bundle->{scenarios}{$id}{$path} = decode_json(<$fh>);
}
is((compare_exit($bundle))[0], 0, 'complete bundle positive control');
for my $probe (
  ['SOA TTL', sub { $_[0]{bind}{zones}{'example.test.zone'}{soa}{ttl} = '17' }, qr/SOA\.ttl/],
  ['root hints', sub { $_[0]{bind}{other_sha256}{'named.ca'} = '1' x 64 }, qr/named\.ca.*content_changed/],
) {
  my $cand = decode_json(encode_json($bundle));
  $probe->[1]->($cand->{scenarios}{$id}{legacy});
  my ($rc, $msg) = compare_exit($bundle, $cand);
  isnt($rc, 0, "$probe->[0] regression fails comparison");
  like($msg, $probe->[2], "$probe->[0] diagnostic names the change");
}
{
  local $ENV{BEHAVIORAL_SCENARIOS} = 'host_create_duplicate_conflict';
  my $sc = $ENV{BEHAVIORAL_SCENARIOS};
  my %obs;
  for my $path (qw(legacy rest_api)) {
    open(my $fh, '<:raw', "$expected/$sc.$path.json") or die $!;
    local $/;
    $obs{$path} = decode_json(<$fh>);
  }
  $obs{rest_api}{steps}[0]{http_status} = 403;
  my ($rc, $msg) = compare_exit({ %$bundle, scenarios => { $sc => \%obs } });
  isnt($rc, 0, 'wrong rejection cannot pass even between identical bundles');
  like($msg, qr/http_status: expected 409, got 403/, 'wrong status diagnostic');
}
my $legacy = $bundle->{scenarios}{$id}{legacy};
{
  local $legacy->{bind}{zones}{'example.test.zone'};
  my ($rc, $msg) = compare_exit($bundle);
  isnt($rc, 0, 'two equally incomplete bundles fail');
  like($msg, qr/missing\/invalid parsed example\.test\.zone/, 'missing zone is identified');
}
{
  local $bundle->{scenarios}{$id}{rest_api};
  isnt((compare_exit($bundle))[0], 0, 'missing path fails');
}
{
  local $legacy->{bind}{checkconf_ok} = 0;
  isnt((compare_exit($bundle))[0], 0, 'failed BIND validation in both bundles fails');
}
{
  local $legacy->{steps}[0]{op} = 'host.delete';
  isnt((compare_exit($bundle))[0], 0, 'wrong step in both bundles fails');
}
eval { select_scenarios("$id,nonexistent") };
like($@, qr/nonexistent/, 'a partially matching selector fails');
eval { collect_bind_state({ %{load_behavioral_config()}, sauron_bin => '/bin/true' }, 'sauron_api', 'test-srv') };
like($@, qr/Missing generated named.conf/, 'successful generator without config is invalid') || diag "Actual empty-output error: $@";
my ($rc) = SauronBehavioral::BindCollector::_exec_capture($^X, '-e', 'kill 15, $$');
isnt($rc, 0, 'terminated child did not succeed');
ok(!match_approved_deviation('vlan_delete_cleanup_deviation', {
  component => 'database', table => 'dhcp_entries', kind => 'row_removed', row_id => 2,
  reference => { id => 2, type => 16, ref => 999 },
}), 'deletion on a different VLAN is not approved');
eval { write_reports("$tmp/input/not-a-directory", {}) };
ok($@, 'report delivery failure is fatal');
{
  mkdir "$tmp/full" or die $!;
  symlink '/dev/full', "$tmp/full/report.json" or die $!;
  eval { write_reports("$tmp/full", { payload => 'z' x 65536 }) };
  like($@, qr/report\.json/, 'report write error names its target');
}
my ($noisy, $output) = SauronBehavioral::BindCollector::_exec_capture($^X, '-e', 'print STDERR "z" x 200000; print STDOUT "ok";');
is($noisy, 0, 'no deadlock on noisy stderr');
is(length($output), 200002, 'both streams retained');
my $soa = "example. 17 IN SOA ns.example. admin.example. 2025010101 1 2 3 4\n";
my $parse = sub { SauronBehavioral::BindCollector::_zone('example.zone','example',3600, $soa . qq{text.example. 300 IN TXT "$_[0]"\n}) };
is($parse->('x y')->{soa}{ttl}, 17, 'explicit SOA TTL retained');
isnt($parse->('x y')->{records}[0]{rdata}, $parse->('x  y')->{records}[0]{rdata}, 'quoted TXT spaces retained');
eval { SauronBehavioral::Normalizer::normalize_serial(POSIX::strftime('%Y%m%d99',localtime)) };
like($@, qr/Unexpected serial/, 'invalid suffix is not normalized');
eval { SauronBehavioral::Normalizer::normalize_db_snapshot({ hosts => [{ cdate => 10 }] }) };
like($@, qr/timestamp/, 'out-of-window timestamp is not normalized');
done_testing;
