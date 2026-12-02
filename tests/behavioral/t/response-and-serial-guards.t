use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP;
use Net::Netmask;
use SauronBehavioral::Config qw(load_behavioral_config);
use SauronBehavioral::BindCollector;
use SauronBehavioral::SerialGuard qw(assert_serials_unchanged assert_zone_serial_guard);
use SauronBehavioral::Observation qw(validate_observation);
use SauronBehavioral::Scenarios qw(select_scenarios);

my $tmp = tempdir(CLEANUP => 1);
my $expected_dir = load_behavioral_config()->{expected_dir};
my $json = JSON::PP->new->canonical;
sub clone { return $json->decode($json->encode($_[0])) }
sub load_observation {
  my ($id, $path) = @_;
  open(my $fh, '<:raw', "$expected_dir/$id.$path.json") or die $!;
  local $/;
  return decode_json(<$fh>);
}

my $host = load_observation('host_create_basic', 'rest_api');
my ($scenario) = @{select_scenarios('host_create_basic')};
eval { validate_observation($scenario, 'rest_api', $host) };
is($@ , '', 'base REST response with IP passes the response contract');
$host->{steps}[0]{response}{ips} = [];
eval { validate_observation($scenario, 'rest_api', clone($host)) };
like($@, qr/response\.ips.*expected 1 entries, got 0/, 'empty response IP list fails admission');
$host = load_observation('host_create_basic', 'rest_api');
$host->{steps}[0]{response}{ips}[0]{reverse} = JSON::PP::false;
eval { validate_observation($scenario, 'rest_api', clone($host)) };
like($@, qr/response\.ips\[0\]\.reverse/, 'changed reverse flag fails admission') || diag "Actual response error: $@";

my $auto = load_observation('host_create_auto_ip', 'rest_api');
my ($auto_scenario) = @{select_scenarios('host_create_auto_ip')};
my $auto_ip = $auto->{steps}[0]{response}{ips}[0]{ip};
ok(Net::Netmask->new2('10.10.1.0/24')->match($auto_ip), 'automatic IP response is checked in its subnet');
eval { validate_observation($auto_scenario, 'rest_api', $auto) };
is($@ , '', 'base automatic IP response passes the response contract');

for my $probe (
  ['host_create_cname_alias', 'cname_txt', 'wrong.example.test.'],
  ['acl_create_and_bind', 'acl', []],
) {
  my ($id, $field, $value) = @$probe;
  my ($sc) = @{select_scenarios($id)};
  my $obs = load_observation($id, 'rest_api');
  $obs->{steps}[0]{response}{$field} = $value;
  eval { validate_observation($sc, 'rest_api', $obs) };
  like($@, qr/$field/, "$id mutation without DB or BIND changes fails on $field");
}

my $guard = $host->{bind}{serial_guard};
ok(assert_serials_unchanged($guard->{zones}, $guard->{after_zones}), 'serial guard positive control');
for my $field (qw(serial serial_date)) {
  my $after = clone($guard->{after_zones});
  $after->{'example.test'}{$field} = defined($after->{'example.test'}{$field}) ? $after->{'example.test'}{$field} + 1 : 1;
  eval { assert_serials_unchanged($guard->{zones}, $after) };
  like($@, qr/--noupdateserial changed zone 'example.test' \Q$field\E/, "rejects post-generator $field change");
}
{
  my $after = clone($guard->{after_zones});
  delete $after->{'example.test'};
  eval { assert_serials_unchanged($guard->{zones}, $after) };
  like($@, qr/zone 'example.test'.*removed/, 'missing zone in after-read cannot pass');
  my $incomplete = load_observation('host_create_basic', 'rest_api');
  delete $incomplete->{bind}{serial_guard}{after_zones};
  eval { validate_observation($scenario, 'rest_api', $incomplete) };
  like($@, qr/(?:missing or failed --noupdateserial guard|invalid serial guard)/, 'missing serial evidence invalidates the whole observation') || diag "Actual guard error: $@";
}

{
  my $reads = 0;
  my ($before_serial, $before_date) = (2025010101, 0);
  my $generated = 0;
  my $read = sub {
    die "simulated post-read failure\n" if ++$reads == 2;
    return { 'example.test' => { id => 1, name => 'example.test', serial => $before_serial, serial_date => $before_date } };
  };
  eval { assert_zone_serial_guard($ENV{BEHAVIORAL_REPORT_DIR}, 'exampledb', sub { $generated++ }, $read) };
  my $read_error = $@;
  is($generated, 1, 'serial guard executes the generator between its reads');
  like($read_error, qr/after generator.*(?:simulated post-read failure|failed)/, 'post-query errors are infrastructure failures') || diag "Actual query error: $read_error";
}

for my $scenario_name ('host_create_basic', 'host_create_cname_alias', 'acl_create_and_bind') {
  local $ENV{BEHAVIORAL_SCENARIOS} = $scenario_name;
  my $mutation = clone({ schema_version => 3, git_rev => 'invalid-response-fixture',
    scenarios => { $scenario_name => { map { $_ => load_observation($scenario_name, $_) } qw(legacy rest_api) } } });
  if ($scenario_name =~ /cname/) { $mutation->{scenarios}{$scenario_name}{rest_api}{steps}[0]{response}{cname_txt} = 'wrong.example.test.' }
  elsif ($scenario_name =~ /^acl_/) { $mutation->{scenarios}{$scenario_name}{rest_api}{steps}[0]{response}{acl}[0]{ip} = '10.99.99.0/24' }
  else { $mutation->{scenarios}{$scenario_name}{rest_api}{steps}[0]{response}{ips} = [] }
  open(my $fh, '>', "$tmp/bundle") or die $!;
  print {$fh} $json->encode($mutation);
  close($fh) or die $!;
  my ($rc, $output) = SauronBehavioral::BindCollector::_exec_capture($^X, "$FindBin::Bin/../bin/compare-bundles.pl",
    '--reference', "$tmp/bundle", '--candidate', "$tmp/bundle");
  isnt($rc, 0, "$scenario_name invalid response fails identical bundle comparison");
  like($output, qr/response/, 'comparison names the response failure');
}

SKIP: {
  skip '--noupdateserial generator mutation requires the real Compose stack', 2 unless -r '/usr/local/sauron/sauron';
  open(my $fh, '<:raw', '/usr/local/sauron/sauron') or die $!;
  local $/;
  my $source = <$fh>;
  my $count = $source =~ s/unless \(\$opt_noupdateserial\)/if (1)/g;
  is($count, 1, 'mutation temporary generator guard, one site only');
  open(my $out, '>:raw', "$tmp/sauron-mutated") or die $!;
  print {$out} $source;
  close($out) or die $!;
  chmod 0755, "$tmp/sauron-mutated" or die $!;
  local $ENV{SAURON_BIN} = "$tmp/sauron-mutated";
  local $ENV{BEHAVIORAL_MODE} = 'legacy_vs_rest_api';
  local $ENV{BEHAVIORAL_SCENARIOS} = 'host_update_ttl_and_ip';
  local $ENV{BEHAVIORAL_REPORT_DIR} = "$tmp/invalid-generator";
  my ($rc, $output) = SauronBehavioral::BindCollector::_exec_capture($^X, "$FindBin::Bin/behavioral.t");
  isnt($rc, 0, 'actual generator serial persistence regression fails differential-only');
  like($output, qr/--noupdateserial changed zone.*(?:serial|serial_date): .* -> .*/, 'generator diagnostic names field and old/new values') || diag $output;
  ok(!-e "$tmp/invalid-generator/proposed", 'invalid serial observation cannot publish proposed snapshots');
}
done_testing;
