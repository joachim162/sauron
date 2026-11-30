package SauronBehavioral::Deviations;
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(match_approved_deviation match_known_inconsistency);
use JSON::PP;
use File::Basename qw(dirname);

my %reason = (
  'adr-0011-acl-delete-detach-nested-row' => 'ADR 0011: detach the nested child ACL reference.',
  'adr-0009-vlan-delete-ipv6-dhcp-cleanup' => 'ADR 0009: remove the IPv6 DHCP entry for the deleted VLAN.',
  'adr-0009-vlan-delete-vmps-fallback-detach' => 'ADR 0009: detach the deleted fallback VLAN.',
  'known-host-history-missing-in-api' => '#27: missing host audit entry.',
  'known-api-missing-set-muid-msid' => '#68: missing zone audit attribution.',
  'known-zone-update-history-info-name' => '#69: zone ID rather than name in audit entry.',
  'known-expiration-zero-vs-null' => '#70: zero vs NULL for expiration.',
  'known-a-entries-replace-all-on-update' => '#71: IP row replaced rather than updated.',
);
my $json = JSON::PP->new->canonical;
my %rules;
{
  my $path = dirname(__FILE__) . '/../../fixtures/parity-differences.json';
  open(my $fh, '<:raw', $path) or die "Cannot read $path: $!";
  local $/;
  my $ledger = decode_json(<$fh>);
  for my $sc (keys %$ledger) {
    for my $entry (@{$ledger->{$sc}}) {
      my $id = $entry->{rule};
      die "Unknown parity rule $id" unless exists $reason{$id};
      $rules{$sc}{$json->encode($entry->{diff})} = { id => $id, reason => $reason{$id} };
    }
  }
}
sub match_approved_deviation { return _match('adr-', @_); }
sub match_known_inconsistency { return _match('known-', @_); }
sub _match {
  my ($prefix, $sc, $diff) = @_;
  my $match = $rules{$sc}{$json->encode($diff)} or return;
  return index($match->{id}, $prefix) == 0 ? $match : undef;
}
1;
