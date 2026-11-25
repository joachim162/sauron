-- Deterministic synthetic base fixture for behavioral regression testing.
-- Loaded into both sauron_legacy and sauron_api before every scenario after
-- TRUNCATE ... RESTART IDENTITY CASCADE so both execution paths begin from
-- byte-for-byte identical relational and sequence state.

-- Ensure required settings & BIND built-in ACLs exist
INSERT INTO settings (setting, value) VALUES ('dbversion', '1.8')
  ON CONFLICT (setting) DO UPDATE SET value = EXCLUDED.value;

INSERT INTO acls (id, server, name, cdate, cuser) VALUES
  (1, -1, 'any',       1700000000, 'seed'),
  (2, -1, 'none',      1700000000, 'seed'),
  (3, -1, 'localhost', 1700000000, 'seed'),
  (4, -1, 'localnets', 1700000000, 'seed');

-- Synthetic root hints (matches tests/behavioral/fixtures/named.root)
INSERT INTO root_servers (server, domain, ttl, type, value) VALUES
  (-1, '.',                    3600000, 'NS',   'A.ROOT-SERVERS.TEST.'),
  (-1, 'A.ROOT-SERVERS.TEST.', 3600000, 'A',    '198.51.100.1'),
  (-1, 'A.ROOT-SERVERS.TEST.', 3600000, 'AAAA', '2001:db8:ffff::1');

-- Synthetic admin user (password: admin, MD5 salt 1000000)
INSERT INTO users (id, username, password, name, email, superuser, gid, flags, cdate, cuser)
VALUES (1, 'admin', 'MD5:1000000:9b7ea939773d91efeb9566ee81f6ceb7',
        'Test Admin', 'admin@example.test', true, -1, 0, 1700000000, 'seed');

-- Synthetic server
INSERT INTO servers (
  id, name, hostname, hostaddr, hostmaster, directory, named_ca,
  ttl, refresh, retry, expire, minimum,
  zones_only, no_roots, masterserver, comment, cdate, cuser
) VALUES (
  1, 'test-srv', 'ns1.example.test.', '192.0.2.10', 'hostmaster.example.test.',
  '/etc/bind', 'named.ca',
  3600, 3600, 900, 604800, 3600,
  false, false, -1, 'Behavioral test server', 1700000000, 'seed'
);

-- VLANs on server 1
INSERT INTO vlans (id, server, name, vlanno, description, comment, cdate, cuser) VALUES
  (1, 1, 'vlan-main',   100, 'Main VLAN',   'Seed main VLAN',   1700000000, 'seed'),
  (2, 1, 'vlan-detach', 200, 'Detach VLAN', 'Seed detach VLAN', 1700000000, 'seed');

-- DHCPv4 (type=6) and DHCPv6 (type=16) entries on vlan-detach plus VMPS fallback
INSERT INTO dhcp_entries (id, type, ref, dhcp, comment) VALUES
  (1, 6,  2, 'option domain-name "detach.example.test"', 'v4 vlan opt'),
  (2, 16, 2, 'option dhcp6.domain-search "detach.example.test"', 'v6 vlan opt');

INSERT INTO vmps (id, server, name, description, mode, nodomainreq, fallback, comment, cdate, cuser) VALUES
  (1, 1, 'vmps-main', 'Seed VMPS domain', 0, 0, 2, 'References vlan-detach', 1700000000, 'seed');

-- Networks on server 1
INSERT INTO nets (
  id, server, net, netname, name, subnet, dummy, vlan, alevel, no_dhcp,
  range_start, range_end, comment, cdate, cuser
) VALUES
  (1, 1, '10.10.0.0/16', 'corp-net', 'Corporate Network', false, false, -1, 0, false,
   NULL, NULL, 'Top-level corporate network', 1700000000, 'seed'),
  (2, 1, '10.10.1.0/24', 'app-sub',  'Application Subnet', true, false, 1, 0, false,
   '10.10.1.100', '10.10.1.200', 'App tier subnet', 1700000000, 'seed'),
  (3, 1, '10.20.0.0/16', 'dept-net', 'Department Network', false, false, -1, 0, false,
   NULL, NULL, 'Top-level department network', 1700000000, 'seed');

-- Host group on server 1
INSERT INTO groups (id, server, name, type, vmps, alevel, comment, cdate, cuser) VALUES
  (1, 1, 'web-servers', 1, -1, 0, 'Web server group', 1700000000, 'seed');

-- Server-owned ACLs for nesting/delete tests (id 5 = child, id 6 = parent referencing child)
INSERT INTO acls (id, server, name, comment, cdate, cuser) VALUES
  (5, 1, 'child_acl',  'Child ACL referenced by parent', 1700000000, 'seed'),
  (6, 1, 'parent_acl', 'Parent ACL containing child',    1700000000, 'seed');

INSERT INTO cidr_entries (id, type, ref, mode, ip, acl, tkey, op, comment) VALUES
  (1, 0, 5, 0, '10.10.50.0/24', -1, -1, 0, 'child cidr'),
  (2, 0, 6, 1, NULL,             5, -1, 0, 'ref child_acl'),
  (3, 0, 6, 0, '10.10.60.0/24', -1, -1, 0, 'parent direct cidr');

-- Zones on server 1 (forward master + reverse master)
INSERT INTO zones (
  id, server, active, dummy, catalog_only, type, reverse, noreverse, flags,
  forward, nnotify, chknames, class, name, hostmaster,
  serial, serial_date, refresh, retry, expire, minimum, ttl,
  comment, reversenet, rdate, cdate, cuser
) VALUES
  (1, 1, true, false, false, 'M', false, false, 0,
   'D', 'D', 'D', 'in', 'example.test', '',
   '2025010101', 1700000000, 3600, 900, 604800, 3600, 3600,
   'Primary test forward zone', NULL, 0, 1700000000, 'seed'),
  (2, 1, true, false, false, 'M', true, false, 0,
   'D', 'D', 'D', 'in', '10.10.in-addr.arpa', '',
   '2025010101', 1700000000, 3600, 900, 604800, 3600, 3600,
   'Primary test reverse zone', '10.10.0.0/16', 0, 1700000000, 'seed');

-- Zone NS records (type=2 -> zone apex hosts id=1 and id=2)
INSERT INTO ns_entries (id, type, ref, ns, comment) VALUES
  (1, 2, 1, 'ns1.example.test.', 'primary ns'),
  (2, 2, 2, 'ns1.example.test.', 'reverse ns');

-- Zone apex hosts (type=10) + seeded regular hosts
INSERT INTO hosts (
  id, zone, type, domain, ttl, class, grp, alias, router, prn, flags,
  ether, ether_alias, info, comment, cdate, cuser
) VALUES
  (1, 1, 10, '@',     NULL, 'IN', -1, -1, 0, false, 0, NULL,           -1, '', 'Zone apex',       1700000000, 'seed'),
  (2, 2, 10, '@',     NULL, 'IN', -1, -1, 0, false, 0, NULL,           -1, '', 'Rev zone apex',   1700000000, 'seed'),
  (3, 1,  1, 'app01', 300,  'IN',  1, -1, 0, false, 0, 'AABBCCDDEE10', -1, 'App server', 'Seed app host', 1700000000, 'seed'),
  (4, 1,  1, 'ns1',   3600, 'IN', -1, -1, 0, false, 0, NULL,           -1, 'DNS server', 'Primary NS',    1700000000, 'seed');

INSERT INTO a_entries (id, host, ip, reverse, forward, comment) VALUES
  (1, 3, '10.10.1.10', true,  true, 'app01 primary ip'),
  (2, 4, '192.0.2.10', false, true, 'ns1 glue ip');

-- Advance all sequences deterministically past seeded IDs
SELECT setval('users_id_seq',        10, true);
SELECT setval('servers_id_seq',      10, true);
SELECT setval('vlans_id_seq',        10, true);
SELECT setval('vmps_id_seq',         10, true);
SELECT setval('nets_id_seq',         10, true);
SELECT setval('groups_id_seq',       10, true);
SELECT setval('acls_id_seq',         10, true);
SELECT setval('cidr_entries_id_seq', 10, true);
SELECT setval('dhcp_entries_id_seq', 10, true);
SELECT setval('zones_id_seq',        10, true);
SELECT setval('ns_entries_id_seq',   10, true);
SELECT setval('hosts_id_seq',        10, true);
SELECT setval('a_entries_id_seq',    10, true);
