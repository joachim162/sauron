package SauronBehavioral::Scenarios;
use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(all_scenarios select_scenarios);

# Declarative, order-independent behavioral scenarios.
# Each scenario starts from a freshly restored base_seed.sql database,
# executes one or more operations identically through each target adapter,
# snapshots the full relational DB state, and runs `sauron --bind` +
# `named-checkconf` + `named-checkzone`.

my @SCENARIOS = (
  {
    id          => 'host_create_basic',
    description => 'Create a type-1 host with IP, MAC, and info; verify forward A + reverse PTR in BIND',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'host.create',
        params => {
          server   => 'test-srv',
          zone     => 'example.test',
          hostname => 'web01',
          type     => 'host',
          ether    => 'AABBCCDDEE01',
          info     => 'Web frontend',
          ips      => [ { ip => '10.10.1.50', reverse => 1, forward => 1 } ],
        },
      },
    ],
  },
  {
    id          => 'host_update_ttl_and_ip',
    description => 'Modify existing host TTL, info, and IP address; verify A/PTR and TTL change in BIND',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'host.update',
        params => {
          server   => 'test-srv',
          zone     => 'example.test',
          hostname => 'app01',
          ttl      => 600,
          info     => 'Updated app server',
          ips      => [ { ip => '10.10.1.11', reverse => 1, forward => 1 } ],
        },
      },
    ],
  },
  {
    id          => 'host_delete',
    description => 'Delete an existing host; verify cascading a_entries deletion, zone rdate bump, and BIND removal',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'host.delete',
        params => {
          server   => 'test-srv',
          zone     => 'example.test',
          hostname => 'app01',
        },
      },
    ],
  },
  {
    id          => 'host_create_auto_ip',
    description => 'Create a type-1 host with automatic IP allocation from subnet 10.10.1.0/24; verify range allocation and BIND A/PTR',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'host.create',
        params => {
          server   => 'test-srv',
          zone     => 'example.test',
          hostname => 'auto01',
          type     => 'host',
          net      => '10.10.1.0/24',
          info     => 'Auto-addressed host',
        },
      },
    ],
  },
  {
    id          => 'host_create_duplicate_conflict',
    rejection_status => 409,
    legacy_error => 'Domain name already in use!',
    description => 'Reject duplicate hostname creation without leaving partial database or BIND changes',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'host.create',
        params => {
          server   => 'test-srv',
          zone     => 'example.test',
          hostname => 'app01',
          type     => 'host',
          ips      => [ { ip => '10.10.1.55', reverse => 1, forward => 1 } ],
        },
      },
    ],
  },
  {
    id          => 'host_create_invalid_ip',
    rejection_status => 400,
    legacy_error => 'Invalid data in form! (code: 1)',
    description => 'Reject invalid IP input on host creation without leaving partial DB state',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'host.create',
        params => {
          server   => 'test-srv',
          zone     => 'example.test',
          hostname => 'badhost',
          type     => 'host',
          ips      => [ { ip => '999.999.999.999', reverse => 1, forward => 1 } ],
        },
      },
    ],
  },
  {
    id          => 'host_create_txt_record',
    description => 'Create a type-13 TXT host and verify cname_txt persistence and BIND TXT record emission',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'host.create',
        params => {
          server   => 'test-srv',
          zone     => 'example.test',
          hostname => '_dmarc',
          type     => 'txt',
          txt_l    => [ { txt => 'v=DMARC1; p=none', comment => 'DMARC policy' } ],
        },
      },
    ],
  },
  {
    id          => 'host_create_cname_alias',
    description => 'Create a type-4 static CNAME alias and verify BIND CNAME emission',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'host.create',
        params => {
          server    => 'test-srv',
          zone      => 'example.test',
          hostname  => 'www',
          type      => 'alias',
          cname_txt => 'app01.example.test.',
          info      => 'Web alias',
        },
      },
    ],
  },
  {
    id          => 'zone_create_master_and_reverse_workflow',
    extra_zones => [qw(dept.example.test 20.10.in-addr.arpa)],
    description => 'Sequential workflow: create master zone, update TTL, create reverse zone from CIDR, add host and set TTL, verifying A + PTR in BIND',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'zone.create',
        params => {
          server  => 'test-srv',
          name    => 'dept.example.test',
          type    => 'M',
          reverse => 0,
          comment => 'Department zone',
        },
      },
      {
        op     => 'zone.update',
        params => {
          server  => 'test-srv',
          zone    => 'dept.example.test',
          ttl     => 1800,
          comment => 'Department zone with custom TTL',
        },
      },
      {
        op     => 'zone.create',
        params => {
          server  => 'test-srv',
          name    => '10.20.0.0/16',
          type    => 'M',
          reverse => 1,
          comment => 'Department reverse zone',
        },
      },
      {
        op     => 'host.create',
        params => {
          server   => 'test-srv',
          zone     => 'dept.example.test',
          hostname => 'db01',
          type     => 'host',
          ips      => [ { ip => '10.20.1.5', reverse => 1, forward => 1 } ],
        },
      },
      {
        op     => 'host.update',
        params => {
          server   => 'test-srv',
          zone     => 'dept.example.test',
          hostname => 'db01',
          ttl      => 900,
        },
      },
    ],
  },
  {
    id          => 'zone_create_catalog_rfc9432',
    extra_zones => ['cat.example.test'],
    description => 'Create RFC 9432 catalog zone (type C); verify ttl=0, minimum=0, and valid BIND catalog zone output',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'zone.create',
        params => {
          server  => 'test-srv',
          name    => 'cat.example.test',
          type    => 'C',
          comment => 'Catalog zone',
        },
      },
    ],
  },
  {
    id          => 'net_create_subnet',
    description => 'Create a subnet under top-level network; verify nets table fields and defaults',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'net.create',
        params => {
          server  => 'test-srv',
          netname => 'office-sub',
          name    => 'Office Subnet',
          net     => '10.10.20.0/24',
          subnet  => 1,
          dummy   => 0,
          comment => 'Floor 2 subnet',
        },
      },
    ],
  },
  {
    id          => 'acl_create_and_bind',
    description => 'Create ACL with ordered CIDR, negated CIDR, and nested built-in ACL rules; verify exact BIND acl block order',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'acl.create',
        params => {
          server  => 'test-srv',
          name    => 'trusted_nets',
          comment => 'Trusted client networks',
          acl     => [
            { mode => 0, ip => '10.10.0.0/16', op => 0, comment => 'corp' },
            { mode => 0, ip => '10.10.99.0/24', op => 1, comment => 'deny guest' },
            { mode => 1, acl => 3, op => 0, comment => 'localhost builtin' },
          ],
        },
      },
    ],
  },
  {
    id          => 'acl_delete_detach_deviation',
    description => 'Delete nested ACL without reassignment; validates ADR 0011 approved deviation handling without hiding other diffs',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'acl.delete',
        params => {
          server => 'test-srv',
          name   => 'child_acl',
        },
      },
    ],
  },
  {
    id          => 'vlan_delete_cleanup_deviation',
    extra_sql => q{INSERT INTO dhcp_entries (id,type,ref,dhcp,comment) VALUES (3,16,1,'option dhcp6.preference 100','unrelated VLAN')},
    description => 'Delete VLAN with IPv4/IPv6 DHCP entries and VMPS fallback; validates ADR 0009 approved deviation handling',
    server      => 'test-srv',
    steps       => [
      {
        op     => 'vlan.delete',
        params => {
          server => 'test-srv',
          name   => 'vlan-detach',
        },
      },
    ],
  },
);

sub all_scenarios {
  return [ @SCENARIOS ];
}

sub select_scenarios {
  my ($filter_csv) = @_;
  return all_scenarios() unless defined $filter_csv && $filter_csv ne '';

  my %want = map { $_ => 1 } split(/\s*,\s*/, $filter_csv, -1);
  my @picked = grep { delete $want{$_->{id}} } @SCENARIOS;
  die "Unknown scenario selector(s): " . join(', ', sort keys %want) . "\n" if keys %want;
  return \@picked;
}

1;
