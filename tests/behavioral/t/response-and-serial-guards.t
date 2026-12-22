use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP;
use Net::Netmask;
use POSIX qw(strftime);
use SauronBehavioral::Config qw(load_behavioral_config);
use SauronBehavioral::BindCollector;
use SauronBehavioral::SerialGuard qw(assert_serials_unchanged assert_zone_serial_guard);
use SauronBehavioral::Observation qw(validate_observation);
use SauronBehavioral::Normalizer qw(normalize_observation);
use SauronBehavioral::ResponseContract qw(validate_rest_response);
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

sub response_mutation_fails {
  my ($id, $step, $name, $mutate, $pattern) = @_;
  my ($sc) = @{select_scenarios($id)};
  my $obs = load_observation($id, 'rest_api');
  $mutate->($obs->{steps}[$step]{response}, $obs->{db});
  eval { validate_observation($sc, 'rest_api', $obs) };
  like($@, $pattern, "$id step " . ($step + 1) . ": $name");
}

sub missing_response_field {
  my ($id, $step, $field) = @_;
  response_mutation_fails(
    $id, $step, "missing response.$field",
    sub { delete $_[0]{$field} },
    qr/missing response\.\Q$field\E/,
  );
}

sub response_contract_failure {
  my ($id, $step, $status, $name, $mutate, $pattern) = @_;
  my ($sc) = @{select_scenarios($id)};
  my $obs = load_observation($id, 'rest_api');
  $mutate->($obs->{steps}[$step]{response}, $obs->{db});
  eval {
    validate_rest_response(
      "$id direct", $sc->{steps}[$step]{op},
      $sc->{steps}[$step]{params} // {}, $obs->{steps}[$step],
      $obs, $status,
    );
  };
  like($@, $pattern, "$id step " . ($step + 1) . ": $name");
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
like($@, qr/response\.ips\[0\]\.reverse/, 'changed reverse flag fails admission');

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

for my $field (qw(
  domain fqdn zone_id server_id server type ttl grp host_group ether info
  comment alias cname_txt ips
)) {
  missing_response_field('host_create_basic', 0, $field);
}

response_mutation_fails('host_create_basic', 0, 'wrong domain',
  sub { $_[0]{domain} = 'wrong' }, qr/response\.domain/);
response_mutation_fails('host_create_basic', 0, 'wrong fqdn',
  sub { $_[0]{fqdn} = 'wrong.example.test' }, qr/response\.fqdn/);
response_mutation_fails('host_create_basic', 0, 'wrong server',
  sub { $_[0]{server} = 'wrong-server' }, qr/response\.server/);
response_mutation_fails('host_create_basic', 0, 'wrong type',
  sub { $_[0]{type} = 'alias' }, qr/response\.type/);
response_mutation_fails('host_create_basic', 0, 'wrong group id',
  sub { $_[0]{grp} = 123 }, qr/response\.grp/);
response_mutation_fails('host_create_basic', 0, 'wrong group name',
  sub { $_[0]{host_group} = 'wrong-group' }, qr/response\.host_group/);
response_mutation_fails('host_create_basic', 0, 'unexpected create TTL',
  sub { $_[0]{ttl} = 123 }, qr/response\.ttl/);
response_mutation_fails('host_create_basic', 0, 'wrong ether',
  sub { $_[0]{ether} = 'DEADBEEF0000' }, qr/response\.ether/);
response_mutation_fails('host_create_basic', 0, 'wrong info',
  sub { $_[0]{info} = 'wrong info' }, qr/response\.info/);
response_mutation_fails('host_create_basic', 0, 'unexpected comment',
  sub { $_[0]{comment} = 'wrong comment' }, qr/response\.comment/);
response_mutation_fails('host_create_basic', 0, 'unexpected cname text',
  sub { $_[0]{cname_txt} = 'wrong.example.test.' }, qr/response\.cname_txt/);
response_mutation_fails('host_create_basic', 0, 'wrong IP',
  sub { $_[0]{ips}[0]{ip} = '10.10.1.51' }, qr/response\.ips\[0\]\.ip/);
response_mutation_fails('host_create_basic', 0, 'wrong forward flag',
  sub { $_[0]{ips}[0]{forward} = JSON::PP::false }, qr/response\.ips\[0\]\.forward/);
response_mutation_fails('host_create_basic', 0, 'Boolean false for null group',
  sub { $_[0]{host_group} = JSON::PP::false }, qr/response\.host_group/);
response_mutation_fails('host_create_basic', 0, 'Boolean true for text info',
  sub { $_[0]{info} = JSON::PP::true }, qr/response\.info/);
response_mutation_fails('net_create_subnet', 0, 'Boolean true for text comment',
  sub { $_[0]{comment} = JSON::PP::true }, qr/response\.comment/);
response_mutation_fails('host_create_basic', 0, 'unexpected success errors',
  sub { $_[0]{errors} = [] }, qr/response\.errors must be absent/);
response_mutation_fails('host_create_basic', 0, 'missing id',
  sub { delete $_[0]{id} }, qr/missing response fields/);

response_mutation_fails('host_update_ttl_and_ip', 0, 'wrong updated TTL',
  sub { $_[0]{ttl} = 601 }, qr/response\.ttl/);
response_mutation_fails('host_update_ttl_and_ip', 0, 'wrong updated info',
  sub { $_[0]{info} = 'wrong info' }, qr/response\.info/);
response_mutation_fails('host_update_ttl_and_ip', 0, 'missing updated IP',
  sub { $_[0]{ips} = [] }, qr/response\.ips.*expected 1 entries, got 0/);

response_mutation_fails('host_create_txt_record', 0, 'wrong type',
  sub { $_[0]{type} = 'host' }, qr/response\.type/);
response_mutation_fails('host_create_txt_record', 0, 'wrong TXT value',
  sub { $_[0]{txt_l}[0]{txt} = 'v=spf1 -all' }, qr/response\.txt_l\[0\]\.txt/);
response_mutation_fails('host_create_txt_record', 0, 'wrong TXT comment',
  sub { $_[0]{txt_l}[0]{comment} = 'wrong comment' }, qr/response\.txt_l\[0\]\.comment/);
response_mutation_fails('host_create_txt_record', 0, 'wrong TXT count',
  sub { $_[0]{txt_l} = [] }, qr/response\.txt_l count mismatch/);
response_mutation_fails('host_create_txt_record', 0, 'wrong cname text',
  sub { $_[0]{cname_txt} = 'wrong.example.test.' }, qr/response\.cname_txt/);

response_mutation_fails('host_create_auto_ip', 0, 'address outside subnet',
  sub {
    my ($r, $db) = @_;
    my ($entry) = grep { $_->{host} == $r->{id} } @{$db->{a_entries}};
    $r->{ips}[0]{ip} = '192.0.2.1';
    $entry->{ip} = '192.0.2.1';
  },
  qr/response\.ips allocated 192\.0\.2\.1 outside 10\.10\.1\.0\/24/);
response_mutation_fails('host_create_auto_ip', 0, 'address outside seeded range',
  sub {
    my ($r, $db) = @_;
    my ($entry) = grep { $_->{host} == $r->{id} } @{$db->{a_entries}};
    $r->{ips}[0]{ip} = '10.10.1.99';
    $entry->{ip} = '10.10.1.99';
  },
  qr/response\.ips 10\.10\.1\.99 outside seeded range/);

response_mutation_fails('host_delete', 0, 'nonempty 204 response',
  sub { $_[0]{unexpected} = 1 }, qr/204 response must be empty/);
response_contract_failure('host_create_duplicate_conflict', 0, 409,
  'empty rejection details', sub { $_[0]{errors} = [] },
  qr/missing rejection details in response\.errors/);

for my $field (qw(name type reversenet reverse dummy server_id serial serial_date)) {
  missing_response_field('zone_create_master_and_reverse_workflow', 0, $field);
}
missing_response_field('zone_create_master_and_reverse_workflow', 1, 'ttl');
missing_response_field('zone_create_catalog_rfc9432', 0, 'ttl');
missing_response_field('zone_create_catalog_rfc9432', 0, 'minimum');

response_mutation_fails('zone_create_master_and_reverse_workflow', 0, 'wrong zone name',
  sub { $_[0]{name} = 'wrong.example.test' }, qr/response\.name/);
response_mutation_fails('zone_create_master_and_reverse_workflow', 0, 'wrong zone type',
  sub { $_[0]{type} = 'S' }, qr/response\.type/);
response_mutation_fails('zone_create_master_and_reverse_workflow', 0, 'unexpected reverse network',
  sub { $_[0]{reversenet} = '10.20.0.0/16' }, qr/response\.reversenet/);
response_mutation_fails('zone_create_master_and_reverse_workflow', 0, 'wrong reverse flag',
  sub { $_[0]{reverse} = JSON::PP::true }, qr/response\.reverse/);
response_mutation_fails('zone_create_master_and_reverse_workflow', 1, 'wrong updated name',
  sub { $_[0]{name} = 'wrong.example.test' }, qr/response\.name/);
response_mutation_fails('zone_create_master_and_reverse_workflow', 1, 'wrong updated type',
  sub { $_[0]{type} = 'S' }, qr/response\.type/);
response_mutation_fails('zone_create_master_and_reverse_workflow', 1, 'wrong updated TTL',
  sub { $_[0]{ttl} = 1801 }, qr/response\.ttl/);
response_mutation_fails('zone_create_master_and_reverse_workflow', 2, 'wrong reverse name',
  sub { $_[0]{name} = 'wrong.in-addr.arpa' }, qr/response\.name/);
response_mutation_fails('zone_create_master_and_reverse_workflow', 2, 'wrong reverse network',
  sub { $_[0]{reversenet} = '10.30.0.0/16' }, qr/response\.reversenet/);
response_mutation_fails('zone_create_master_and_reverse_workflow', 2, 'missing reverse flag',
  sub { $_[0]{reverse} = JSON::PP::false }, qr/response\.reverse/);
response_mutation_fails('zone_create_catalog_rfc9432', 0, 'wrong catalog name',
  sub { $_[0]{name} = 'wrong.example.test' }, qr/response\.name/);
response_mutation_fails('zone_create_catalog_rfc9432', 0, 'wrong catalog type',
  sub { $_[0]{type} = 'M' }, qr/response\.type/);
response_mutation_fails('zone_create_catalog_rfc9432', 0, 'nonzero catalog TTL',
  sub { $_[0]{ttl} = 1 }, qr/response\.ttl/);
response_mutation_fails('zone_create_catalog_rfc9432', 0, 'nonzero catalog minimum',
  sub { $_[0]{minimum} = 1 }, qr/response\.minimum/);

for my $field (qw(
  netname name net comment subnet dummy no_dhcp vlan vlan_name
  range_start range_end alevel
)) {
  missing_response_field('net_create_subnet', 0, $field);
}
response_mutation_fails('net_create_subnet', 0, 'wrong netname',
  sub { $_[0]{netname} = 'wrong-net' }, qr/response\.netname/);
response_mutation_fails('net_create_subnet', 0, 'wrong network name',
  sub { $_[0]{name} = 'Wrong network' }, qr/response\.name/);
response_mutation_fails('net_create_subnet', 0, 'wrong network CIDR',
  sub { $_[0]{net} = '10.10.20.0/25' }, qr/response\.net/);
response_mutation_fails('net_create_subnet', 0, 'wrong network comment',
  sub { $_[0]{comment} = 'wrong comment' }, qr/response\.comment/);
response_mutation_fails('net_create_subnet', 0, 'wrong subnet flag',
  sub { $_[0]{subnet} = JSON::PP::false }, qr/response\.subnet/);
response_mutation_fails('net_create_subnet', 0, 'wrong dummy flag',
  sub { $_[0]{dummy} = JSON::PP::true }, qr/response\.dummy/);
response_mutation_fails('net_create_subnet', 0, 'wrong no-DHCP flag',
  sub { $_[0]{no_dhcp} = JSON::PP::true }, qr/response\.no_dhcp/);
response_mutation_fails('net_create_subnet', 0, 'wrong VLAN',
  sub { $_[0]{vlan} = 1 }, qr/response\.vlan/);
response_mutation_fails('net_create_subnet', 0, 'wrong VLAN name',
  sub { $_[0]{vlan_name} = 'vlan-main' }, qr/response\.vlan_name/);
response_mutation_fails('net_create_subnet', 0, 'wrong range start',
  sub { $_[0]{range_start} = '10.10.20.2' }, qr/response\.range_start/);
response_mutation_fails('net_create_subnet', 0, 'wrong range end',
  sub { $_[0]{range_end} = '10.10.20.253' }, qr/response\.range_end/);
response_mutation_fails('net_create_subnet', 0, 'wrong alevel',
  sub { $_[0]{alevel} = 1 }, qr/response\.alevel/);

for my $field (qw(name comment acl ref_count server_id)) {
  missing_response_field('acl_create_and_bind', 0, $field);
}
response_mutation_fails('acl_create_and_bind', 0, 'wrong ACL name',
  sub { $_[0]{name} = 'wrong_acl' }, qr/response\.name/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong ACL comment',
  sub { $_[0]{comment} = 'wrong comment' }, qr/response\.comment/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong reference count',
  sub { $_[0]{ref_count} = 1 }, qr/response\.ref_count/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong first mode',
  sub { $_[0]{acl}[0]{mode} = 1 }, qr/response\.acl\[0\]\.mode/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong first IP',
  sub { $_[0]{acl}[0]{ip} = '192.0.2.0/24' }, qr/response\.acl\[0\]\.ip/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong first nested ACL',
  sub { $_[0]{acl}[0]{acl} = 5 }, qr/response\.acl\[0\]\.acl/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong first tkey',
  sub { $_[0]{acl}[0]{tkey} = 0 }, qr/response\.acl\[0\]\.tkey/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong first operator',
  sub { $_[0]{acl}[0]{op} = 1 }, qr/response\.acl\[0\]\.op/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong first comment',
  sub { $_[0]{acl}[0]{comment} = 'wrong' }, qr/response\.acl\[0\]\.comment/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong nested mode',
  sub { $_[0]{acl}[2]{mode} = 0 }, qr/response\.acl\[2\]\.mode/);
response_mutation_fails('acl_create_and_bind', 0, 'unexpected nested IP',
  sub { $_[0]{acl}[2]{ip} = '192.0.2.1' }, qr/response\.acl\[2\]\.ip/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong nested ACL',
  sub { $_[0]{acl}[2]{acl} = 4 }, qr/response\.acl\[2\]\.acl/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong nested tkey',
  sub { $_[0]{acl}[2]{tkey} = 0 }, qr/response\.acl\[2\]\.tkey/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong nested operator',
  sub { $_[0]{acl}[2]{op} = 1 }, qr/response\.acl\[2\]\.op/);
response_mutation_fails('acl_create_and_bind', 0, 'wrong nested comment',
  sub { $_[0]{acl}[2]{comment} = 'wrong' }, qr/response\.acl\[2\]\.comment/);

my ($net_sc) = @{select_scenarios('net_create_subnet')};
my $net_obs = load_observation('net_create_subnet', 'rest_api');
my $net_params = clone($net_sc->{steps}[0]{params});
$net_params->{range_start} = '10.10.20.20';
$net_params->{range_end} = '10.10.20.30';
my $net_response = clone($net_obs->{steps}[0]{response});
$net_response->{range_start} = '10.10.20.20';
$net_response->{range_end} = '10.10.20.30';
eval {
  validate_rest_response('explicit ranges', 'net.create', $net_params,
    { response => $net_response }, $net_obs, 201);
};
is($@, '', 'explicit network ranges pass when returned unchanged');
$net_response->{range_end} = '10.10.20.31';
eval {
  validate_rest_response('explicit ranges', 'net.create', $net_params,
    { response => $net_response }, $net_obs, 201);
};
like($@, qr/response\.range_end/, 'changed explicit range end fails');

my $net_defaults_params = clone($net_sc->{steps}[0]{params});
$net_defaults_params->{vlan} = 1;
$net_defaults_params->{vlan_name} = 'Main VLAN';
$net_defaults_params->{alevel} = 2;
$net_defaults_params->{no_dhcp} = JSON::PP::true;
my $net_defaults_response = clone($net_obs->{steps}[0]{response});
$net_defaults_response->{vlan} = 1;
$net_defaults_response->{vlan_name} = 'Main VLAN';
$net_defaults_response->{alevel} = 2;
$net_defaults_response->{no_dhcp} = JSON::PP::true;
eval {
  validate_rest_response('network defaults', 'net.create', $net_defaults_params,
    { response => $net_defaults_response }, $net_obs, 201);
};
is($@, '', 'explicit network fields override contract defaults');
$net_defaults_response->{alevel} = 3;
eval {
  validate_rest_response('network defaults', 'net.create', $net_defaults_params,
    { response => $net_defaults_response }, $net_obs, 201);
};
like($@, qr/response\.alevel/, 'changed explicit alevel fails');

my $net_no_comment_params = clone($net_sc->{steps}[0]{params});
delete $net_no_comment_params->{comment};
my $net_no_comment_response = clone($net_obs->{steps}[0]{response});
$net_no_comment_response->{comment} = '';
eval {
  validate_rest_response('network empty comment', 'net.create', $net_no_comment_params,
    { response => $net_no_comment_response }, $net_obs, 201);
};
is($@, '', 'omitted network comment accepts the empty-string default');

my ($grp_sc) = @{select_scenarios('host_create_basic')};
my $grp_obs = load_observation('host_create_basic', 'rest_api');
my $grp_params = clone($grp_sc->{steps}[0]{params});
$grp_params->{grp} = 1;
my $grp_response = clone($grp_obs->{steps}[0]{response});
$grp_response->{grp} = 1;
$grp_response->{host_group} = 'web-servers';
eval {
  validate_rest_response('host group', 'host.create', $grp_params,
    { response => $grp_response }, $grp_obs, 201);
};
is($@, '', 'positive host group reference uses the fixture group name');
$grp_response->{host_group} = 'wrong-group';
eval {
  validate_rest_response('host group', 'host.create', $grp_params,
    { response => $grp_response }, $grp_obs, 201);
};
like($@, qr/response\.host_group/, 'wrong host group name fails');

my ($zone_sc) = @{select_scenarios('zone_create_master_and_reverse_workflow')};
my $zone_obs = load_observation('zone_create_master_and_reverse_workflow', 'rest_api');
my $zone_params = clone($zone_sc->{steps}[0]{params});
$zone_params->{ttl} = 1200;
my $zone_response = clone($zone_obs->{steps}[0]{response});
$zone_response->{ttl} = 1200;
eval {
  validate_rest_response('zone create TTL', 'zone.create', $zone_params,
    { response => $zone_response }, $zone_obs, 201);
};
is($@, '', 'zone create with explicit TTL passes');
$zone_response->{ttl} = 1201;
eval {
  validate_rest_response('zone create TTL', 'zone.create', $zone_params,
    { response => $zone_response }, $zone_obs, 201);
};
like($@, qr/response\.ttl/, 'changed explicit zone TTL fails');

my ($acl_sc) = @{select_scenarios('acl_create_and_bind')};
my $acl_obs = load_observation('acl_create_and_bind', 'rest_api');
my $acl_params = clone($acl_sc->{steps}[0]{params});
$acl_params->{acl}[2]{mode} = 2;
$acl_params->{acl}[2]{tkey} = 7;
my $acl_response = clone($acl_obs->{steps}[0]{response});
$acl_response->{acl}[2]{mode} = 2;
$acl_response->{acl}[2]{ip} = undef;
$acl_response->{acl}[2]{acl} = -1;
$acl_response->{acl}[2]{tkey} = 7;
eval {
  validate_rest_response('ACL tkey member', 'acl.create', $acl_params,
    { response => $acl_response }, $acl_obs, 201);
};
is($@, '', 'TSIG-key ACL member passes with its key reference');
$acl_response->{acl}[2]{tkey} = 8;
eval {
  validate_rest_response('ACL tkey member', 'acl.create', $acl_params,
    { response => $acl_response }, $acl_obs, 201);
};
like($@, qr/response\.acl\[2\]\.tkey/, 'wrong TSIG-key reference fails');

my $guard = $host->{bind}{serial_guard};
ok(assert_serials_unchanged($guard->{zones}, $guard->{after_zones}), 'serial guard positive control');
for my $field (qw(serial serial_date)) {
  my $after = clone($guard->{after_zones});
  $after->{'example.test'}{$field} = defined($after->{'example.test'}{$field}) ? $after->{'example.test'}{$field} + 1 : 1;
  eval { assert_serials_unchanged($guard->{zones}, $after) };
  like($@, qr/--noupdateserial changed zone 'example.test' \Q$field\E/, "rejects post-generator $field change");
}
{
  my $obs = load_observation('host_create_basic', 'rest_api');
  my $day = strftime('%Y%m%d', localtime);
  my ($before_serial, $after_serial) = ("${day}01", "${day}02");
  $obs->{bind}{serial_guard}{zones}{'example.test'}{serial} = $before_serial;
  $obs->{bind}{serial_guard}{after_zones}{'example.test'}{serial} = $after_serial;
  my $normalized = normalize_observation($obs);
  $normalized->{schema_version} = 3;
  eval { validate_observation($scenario, 'rest_api', $normalized) };
  like($@, qr/serial: '\Q$before_serial\E' -> '\Q$after_serial\E'/,
    'serial evidence is not hidden by auto-serial normalization');
}
{
  my $obs = load_observation('host_create_basic', 'rest_api');
  $obs->{bind}{serial_guard}{zones}{'example.test'}{serial_date} = 1700000001;
  $obs->{bind}{serial_guard}{after_zones}{'example.test'}{serial_date} = 1700000002;
  my $normalized = normalize_observation($obs);
  $normalized->{schema_version} = 3;
  eval { validate_observation($scenario, 'rest_api', $normalized) };
  like($@, qr/serial_date: '1700000001' -> '1700000002'/,
    'serial_date evidence is not hidden by timestamp normalization');
}
{
  my $after = clone($guard->{after_zones});
  delete $after->{'example.test'};
  eval { assert_serials_unchanged($guard->{zones}, $after) };
  like($@, qr/zone 'example.test'.*removed/, 'missing zone in after-read cannot pass');
  my $incomplete = load_observation('host_create_basic', 'rest_api');
  delete $incomplete->{bind}{serial_guard}{after_zones};
  eval { validate_observation($scenario, 'rest_api', $incomplete) };
  like($@, qr/(?:missing or failed --noupdateserial guard|invalid serial guard)/, 'missing serial evidence invalidates the whole observation');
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
  like($read_error, qr/after generator.*(?:simulated post-read failure|failed)/, 'post-query errors are infrastructure failures');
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
  skip '--noupdateserial generator mutation requires the real Compose stack', 4 unless -r '/usr/local/sauron/sauron';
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
  like($output, qr/--noupdateserial changed zone.*(?:serial|serial_date): .* -> .*/, 'generator diagnostic names field and old/new values');
  ok(!-e "$tmp/invalid-generator/proposed", 'invalid serial observation cannot publish proposed snapshots');
}
done_testing;
