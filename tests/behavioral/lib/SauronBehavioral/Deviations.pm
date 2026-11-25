package SauronBehavioral::Deviations;
use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(
  match_approved_deviation
  match_known_inconsistency
  list_approved_deviations
  list_known_inconsistencies
);

# ---------------------------------------------------------------------------
# 1. Formally APPROVED deviations (backed by ADRs)
# ---------------------------------------------------------------------------
# Applied only in Mode A (legacy_vs_rest_api). Never applied in golden_master
# or cross_revision modes. Narrowly scoped to exact table/field predicates.

my @APPROVED = (
  {
    id        => 'adr-0011-acl-delete-detach-nested-row',
    scenario  => 'acl_delete_detach_deviation',
    component => 'database',
    table     => 'cidr_entries',
    reason    => 'ADR 0011: Repository::Acl::acl_delete removes detached nested type=0 member rows so containing ACLs remain valid; legacy BackEnd::delete_acl only updates type>0 rows and leaves the nested row dangling on the deleted ACL ID.',
    match     => sub {
      my ($diff) = @_;
      return 0 unless ($diff->{table} // '') eq 'cidr_entries';
      return 1 if ($diff->{kind} // '') eq 'row_removed'
        && ($diff->{reference}{type} // -1) == 0
        && ($diff->{reference}{acl}  // -1) == 5;
      return 0;
    },
  },
  {
    id        => 'adr-0009-vlan-delete-ipv6-dhcp-cleanup',
    scenario  => 'vlan_delete_cleanup_deviation',
    component => 'database',
    table     => 'dhcp_entries',
    reason    => 'ADR 0009 (issue #44): Repository::Vlan::vlan_delete cleans up IPv6 dhcp_entries (type=16) in one transaction; legacy BackEnd::delete_vlan orphans them.',
    match     => sub {
      my ($diff) = @_;
      return 0 unless ($diff->{table} // '') eq 'dhcp_entries';
      return 1 if ($diff->{kind} // '') eq 'row_removed'
        && ($diff->{reference}{type} // -1) == 16;
      return 0;
    },
  },
  {
    id        => 'adr-0009-vlan-delete-vmps-fallback-detach',
    scenario  => 'vlan_delete_cleanup_deviation',
    component => 'database',
    table     => 'vmps',
    reason    => 'ADR 0009 (issue #44): Repository::Vlan::vlan_delete resets vmps.fallback to -1 when the referenced VLAN is deleted; legacy BackEnd::delete_vlan leaves a dangling fallback ID.',
    match     => sub {
      my ($diff) = @_;
      return 0 unless ($diff->{table} // '') eq 'vmps';
      return 1 if ($diff->{kind} // '') eq 'field_changed'
        && ($diff->{field} // '') eq 'fallback'
        && ($diff->{candidate} // 0) == -1;
      return 0;
    },
  },
);

# ---------------------------------------------------------------------------
# 2. Pre-existing KNOWN INCONSISTENCIES (NOT formally approved!)
# ---------------------------------------------------------------------------
# Empirically discovered behavioral discrepancies between Legacy CGI and REST
# API that pre-date this test framework and have not yet been resolved or
# formally accepted via ADR.
#
# They are NEVER classified as "approved":
# - Reported separately as KNOWN_INCONSISTENCY (TAP TODO by default).
# - Fail hard when BEHAVIORAL_STRICT_KNOWN=1.
# - Any OTHER difference in the same scenario (e.g. BIND, TTL, IP, other DB
#   columns) still fails immediately!

my @KNOWN_INCONSISTENCIES = (
  {
    id        => 'known-host-history-missing-in-api',
    scenario  => '*',
    component => 'database',
    table     => 'history',
    reason    => 'Pre-existing inconsistency: Sauron::CGI::Hosts records host ADD/EDIT/DELETE rows in history (type=1), while SauronAPI::Repository::Host does not call update_history().',
    match     => sub {
      my ($diff) = @_;
      return 0 unless ($diff->{table} // '') eq 'history';
      return 1 if ($diff->{kind} // '') eq 'row_removed'
        && ($diff->{reference}{type} // -1) == 1;
      return 0;
    },
  },
  {
    id        => 'known-api-missing-set-muid-msid',
    scenario  => '*',
    component => 'database',
    table     => 'history',
    reason    => 'Pre-existing inconsistency: SauronAPI.pm calls set_muser() but never calls set_muid_msid(), so BackEnd zone history rows record uid=-1 and sid=-1 instead of the authenticated user ID.',
    match     => sub {
      my ($diff) = @_;
      return 0 unless ($diff->{table} // '') eq 'history';
      return 1 if ($diff->{kind} // '') eq 'field_changed'
        && (($diff->{field} // '') eq 'uid' || ($diff->{field} // '') eq 'sid')
        && ($diff->{candidate} // 0) == -1;
      return 0;
    },
  },
  {
    id        => 'known-zone-update-history-info-name',
    scenario  => 'zone_create_master_and_reverse_workflow',
    component => 'database',
    table     => 'history',
    reason    => 'Pre-existing inconsistency: Repository::Zone::zone_update omits name when calling BackEnd::update_zone, logging "name: ID=11" in history.info instead of the zone name.',
    match     => sub {
      my ($diff) = @_;
      return 0 unless ($diff->{table} // '') eq 'history';
      return 1 if ($diff->{kind} // '') eq 'field_changed'
        && ($diff->{field} // '') eq 'info'
        && ($diff->{candidate} // '') =~ /^name: ID=\d+/;
      return 0;
    },
  },
  {
    id        => 'known-expiration-zero-vs-null',
    scenario  => '*',
    component => 'database',
    table     => 'hosts,zones',
    reason    => 'Pre-existing inconsistency: Legacy CGI form_check_form coerces empty expiration fields to integer 0, whereas REST API leaves expiration NULL when omitted.',
    match     => sub {
      my ($diff) = @_;
      return 0 unless ($diff->{table} // '') =~ /^(?:hosts|zones)$/;
      return 1 if ($diff->{kind} // '') eq 'field_changed'
        && ($diff->{field} // '') eq 'expiration'
        && defined($diff->{reference}) && "$diff->{reference}" eq '0'
        && !defined($diff->{candidate});
      return 0;
    },
  },
  {
    id        => 'known-a-entries-replace-all-on-update',
    scenario  => 'host_update_ttl_and_ip',
    component => 'database',
    table     => 'a_entries',
    reason    => 'Pre-existing inconsistency: Legacy CGI updates existing a_entries row in-place (preserving id and comment), whereas REST API FieldCodec::encode_update deletes and re-inserts a_entries (new id, comment=NULL). BIND output is equivalent.',
    match     => sub {
      my ($diff) = @_;
      return 0 unless ($diff->{table} // '') eq 'a_entries';
      return 1 if ($diff->{kind} // '') eq 'row_removed'
        && ($diff->{reference}{host} // 0) == 3
        && ($diff->{reference}{ip}   // '') eq '10.10.1.11';
      return 1 if ($diff->{kind} // '') eq 'row_added'
        && ($diff->{candidate}{host} // 0) == 3
        && ($diff->{candidate}{ip}   // '') eq '10.10.1.11';
      return 0;
    },
  },
  {
    id        => 'known-legacy-cgi-disable-missing-ip',
    scenario  => 'host_disable_reservation',
    component => 'response',
    table     => 'hosts',
    reason    => 'Pre-existing inconsistency: Legacy CGI Sauron/CGI/Hosts.pm Disable calls update_host({id=>$id, type=>101}) without ip, failing BackEnd host_required_data_error (-27), whereas REST API carries existing ips and succeeds.',
    match     => sub {
      my ($diff) = @_;
      return 1 if ($diff->{component} // '') eq 'response'
        && ($diff->{op} // '') eq 'host.disable'
        && ($diff->{reference} // '') =~ /^rejected/
        && ($diff->{candidate} // '') eq 'ok';
      return 0;
    },
  },
);

sub list_approved_deviations {
  return [ map { +{
    id        => $_->{id},
    scenario  => $_->{scenario},
    component => $_->{component},
    table     => $_->{table},
    reason    => $_->{reason},
  } } @APPROVED ];
}

sub list_known_inconsistencies {
  return [ map { +{
    id        => $_->{id},
    scenario  => $_->{scenario},
    component => $_->{component},
    table     => $_->{table},
    reason    => $_->{reason},
  } } @KNOWN_INCONSISTENCIES ];
}

sub match_approved_deviation {
  my ($scenario_id, $diff) = @_;
  return _match_list(\@APPROVED, $scenario_id, $diff);
}

sub match_known_inconsistency {
  my ($scenario_id, $diff) = @_;
  return _match_list(\@KNOWN_INCONSISTENCIES, $scenario_id, $diff);
}

sub _match_list {
  my ($list, $scenario_id, $diff) = @_;
  for my $rule (@$list) {
    next unless $rule->{scenario} eq '*' || $rule->{scenario} eq $scenario_id;
    next unless $rule->{component} eq $diff->{component};
    if ($rule->{match}->($diff)) {
      return {
        id     => $rule->{id},
        reason => $rule->{reason},
      };
    }
  }
  return undef;
}

1;
