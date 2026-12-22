package SauronBehavioral::ResponseContract;
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(validate_rest_response);
use JSON::PP ();
use Net::Netmask;

sub validate_rest_response {
  my ($label, $op, $params, $result, $obs, $status) = @_;
  my $r = $result->{response};
  _die($label, 'response must be a JSON object') unless ref($r) eq 'HASH';
  if ($status >= 400) {
    _die($label, 'missing rejection details in response.errors') unless ref($r->{errors}) eq 'ARRAY' && @{$r->{errors}};
    return 1;
  }
  _die($label, 'response.errors must be absent') if exists $r->{errors};
  return _die($label, '204 response must be empty') if $status == 204 && %$r;
  return 1 if $status == 204;
  _require($label, $r, 'id');
  if ($op eq 'host.create' || $op eq 'host.update') { _host($obs->{db}, $label, $op, $params, $r) }
  elsif ($op eq 'zone.create' || $op eq 'zone.update') { _zone($label, $params, $r, $op) }
  elsif ($op eq 'net.create') { _net($label, $params, $r) }
  elsif ($op eq 'acl.create') { _acl($label, $params, $r) }
  else { _die($label, "no response contract for $op") }
  return 1;
}

sub _host {
  my ($db, $label, $op, $p, $r) = @_;
  _require($label, $r, qw(domain fqdn zone_id server_id server type ttl grp host_group ether info comment alias cname_txt ips));
  _same($label, 'response.domain', $p->{hostname}, $r->{domain});
  _same($label, 'response.type', $p->{type} // 'host', $r->{type});
  _same($label, 'response.fqdn', "$p->{hostname}.$p->{zone}", $r->{fqdn});
  _same($label, 'response.server', $p->{server}, $r->{server});
  my ($host) = grep { ($_->{domain} // '') eq $p->{hostname} } @{$db->{hosts}};
  my $group_id = exists $p->{grp} ? $p->{grp} : $host ? $host->{grp} : -1;
  _same($label, 'response.grp', $group_id, $r->{grp});
  if ($group_id > 0) {
    my ($grp) = grep { $_->{id} == $group_id } @{$db->{groups}};
    _same($label, 'response.host_group', $grp ? $grp->{name} : '<missing seeded group>', $r->{host_group});
  } else {
    _same($label, 'response.host_group', undef, $r->{host_group});
  }
  for my $field (qw(ttl ether info comment cname_txt)) {
    if (exists $p->{$field}) { _same($label, "response.$field", $p->{$field}, $r->{$field}) }
    elsif ($field eq 'ttl' && $op eq 'host.create') { _same($label, 'response.ttl', undef, $r->{ttl}) }
    elsif ($host) { _same($label, "response.$field", $host->{$field}, $r->{$field}) }
  }
  my $expected = $p->{ips};
  if (!$expected) {
    $expected = [ map { +{ ip => $_->{ip}, reverse => ($_->{reverse} // 'f') eq 't' ? 1 : 0,
      forward => ($_->{forward} // 'f') eq 't' ? 1 : 0 } } grep { $_->{host} == $host->{id} }
      @{$db->{a_entries}} ] if $host;
  }
  $expected //= [];
  _die($label, 'response.ips must be an array') unless ref($r->{ips}) eq 'ARRAY';
  _die($label, 'response.ips: expected ' . @$expected . ' entries, got ' . @{$r->{ips}})
    unless @{$r->{ips}} == @$expected;
  for my $i (0 .. $#$expected) {
    my ($want, $got) = ($expected->[$i], $r->{ips}[$i]);
    _require($label, $got, qw(ip reverse forward));
    _same($label, "response.ips[$i].ip", $want->{ip}, $got->{ip});
    _same($label, "response.ips[$i].reverse", $want->{reverse} // 1, $got->{reverse});
    _same($label, "response.ips[$i].forward", $want->{forward} // 1, $got->{forward});
  }
  if ($p->{net}) {
    my $mask = Net::Netmask->new2($p->{net});
    _die($label, "invalid fixture IP range $p->{net}") unless $mask;
    for my $ip (@{$r->{ips}}) { _die($label, "response.ips allocated $ip->{ip} outside $p->{net}") unless $mask->match($ip->{ip}) }
    my ($net) = grep { ($_->{net} // '') eq $p->{net} } @{$db->{nets}};
    if ($net && defined $net->{range_start} && defined $net->{range_end}) {
      _die($label, "response.ips $r->{ips}[0]{ip} outside seeded range $net->{range_start} - $net->{range_end}")
        if _ipv4_number($r->{ips}[0]{ip}) < _ipv4_number($net->{range_start})
          || _ipv4_number($r->{ips}[0]{ip}) > _ipv4_number($net->{range_end});
    }
  }
  if ($p->{txt_l}) {
    _require($label, $r, 'txt_l');
    _die($label, 'response.txt_l count mismatch') unless ref($r->{txt_l}) eq 'ARRAY' && @{$r->{txt_l}} == @{$p->{txt_l}};
    for my $i (0 .. $#{$p->{txt_l}}) {
      _same($label, "response.txt_l[$i].txt", $p->{txt_l}[$i]{txt}, $r->{txt_l}[$i]{txt});
      _same($label, "response.txt_l[$i].comment", $p->{txt_l}[$i]{comment} // '', $r->{txt_l}[$i]{comment});
    }
  }
}

sub _zone {
  my ($label, $p, $r, $op) = @_;
  _require($label, $r, qw(name type reversenet reverse dummy server_id serial serial_date));
  _require($label, $r, 'ttl') if $op eq 'zone.update' || exists $p->{ttl} || ($p->{type} // '') eq 'C';
  _require($label, $r, 'minimum') if ($p->{type} // '') eq 'C';
  my $name = $op eq 'zone.update' ? $p->{zone} : $p->{name};
  if (($p->{reverse} || '') && !ref($p->{reverse})) { $name = _reverse_name($name) }
  _same($label, 'response.name', $name, $r->{name});
  _same($label, 'response.type', $p->{type} // 'M', $r->{type});
  if ($op eq 'zone.create') {
    _same($label, 'response.reversenet', (($p->{reverse} || '') && !ref($p->{reverse})) ? $p->{name} : undef, $r->{reversenet});
    _same($label, 'response.reverse', $p->{reverse} ? 1 : 0, $r->{reverse});
  }
  _same($label, 'response.ttl', $p->{ttl}, $r->{ttl}) if exists $p->{ttl};
  _same($label, 'response.ttl', 0, $r->{ttl}) && _same($label, 'response.minimum', 0, $r->{minimum}) if ($p->{type} // '') eq 'C';
}

sub _net {
  my ($label, $p, $r) = @_;
  _require($label, $r, qw(netname name net comment subnet dummy no_dhcp vlan vlan_name range_start range_end alevel));
  for my $field (qw(netname name net)) { _same($label, "response.$field", $p->{$field}, $r->{$field}) }
  my %defaults = (
    comment   => '',
    alevel    => 0,
    no_dhcp   => 0,
    vlan      => -1,
    vlan_name => undef,
  );
  for my $field (qw(comment alevel no_dhcp vlan vlan_name)) {
    my $want = exists $p->{$field} ? $p->{$field} : $defaults{$field};
    _same($label, "response.$field", $want, $r->{$field});
  }
  if (exists $p->{range_start} || exists $p->{range_end}) {
    for my $field (qw(range_start range_end)) {
      next unless exists $p->{$field};
      _same($label, "response.$field", $p->{$field}, $r->{$field});
    }
  } else {
    my $mask = Net::Netmask->new2($p->{net}) or _die($label, "invalid CIDR $p->{net}");
    my $base = _ipv4_number($mask->base);
    _same($label, 'response.range_start', _ipv4_address($base + 1), $r->{range_start});
    _same($label, 'response.range_end', _ipv4_address($base + $mask->size - 2), $r->{range_end});
  }
  for my $field (qw(subnet dummy)) { _same($label, "response.$field", $p->{$field} ? 1 : 0, $r->{$field}) }
}

sub _acl {
  my ($label, $p, $r) = @_;
  _require($label, $r, qw(name comment acl ref_count server_id));
  _same($label, 'response.name', $p->{name}, $r->{name});
  _same($label, 'response.comment', $p->{comment} // '', $r->{comment});
  _same($label, 'response.ref_count', 0, $r->{ref_count});
  my $want = $p->{acl} // [];
  _die($label, 'response.acl must be an array') unless ref($r->{acl}) eq 'ARRAY';
  _die($label, 'response.acl member count mismatch') unless @{$r->{acl}} == @$want;
  for my $i (0 .. $#$want) {
    my ($e, $a) = ($want->[$i], $r->{acl}[$i]);
    _require($label, $a, qw(mode ip acl tkey op comment));
    _same($label, "response.acl[$i].mode", $e->{mode} // 0, $a->{mode});
    _same($label, "response.acl[$i].ip", $e->{mode} ? undef : $e->{ip}, $a->{ip});
    _same($label, "response.acl[$i].acl", $e->{mode} == 1 ? $e->{acl} : -1, $a->{acl});
    _same($label, "response.acl[$i].tkey", $e->{mode} == 2 ? $e->{tkey} : -1, $a->{tkey});
    _same($label, "response.acl[$i].op", $e->{op} // 0, $a->{op});
    _same($label, "response.acl[$i].comment", $e->{comment} // '', $a->{comment});
  }
}

sub _reverse_name {
  my ($net, $bits) = split m{/}, $_[0];
  my $keep = $bits / 8;
  die "Unsupported reverse-zone fixture $_[0]\n" if $keep != int($keep) || $keep < 1 || $keep > 4;
  return join('.', reverse((split /\./, $net)[0 .. $keep - 1])) . '.in-addr.arpa';
}

sub _ipv4_address { return join '.', unpack 'C4', pack 'N', $_[0] }

sub _ipv4_number {
  my @parts = split /\./, $_[0];
  die "Invalid IPv4 address $_[0]\n" unless @parts == 4 && !grep { !/^\d+$/ || $_ > 255 } @parts;
  return unpack 'N', pack 'C4', @parts;
}

sub _require {
  my ($label, $r, @fields) = @_;
  unless (ref($r) eq 'HASH') { _die($label, 'response entry is not an object') }
  for (@fields) { _die($label, "missing response.$_") unless exists $r->{$_} }
}
sub _same {
  my ($label, $field, $expected, $actual) = @_;
  my $same;
  if (JSON::PP::is_bool($actual) || JSON::PP::is_bool($expected)) {
    $same = _boolean_compatible($actual)
      && _boolean_compatible($expected)
      && (!!$actual == !!$expected);
  }
  elsif (!defined $actual || !defined $expected) { $same = !defined $actual && !defined $expected }
  else { $same = "$actual" eq "$expected" }
  _die($label, "$field: expected " . _show($expected) . ', got ' . _show($actual)) unless $same;
}

sub _boolean_compatible {
  my ($value) = @_;
  return 1 if JSON::PP::is_bool($value);
  return 0 if !defined $value || ref $value;
  return $value =~ /^[01]\z/;
}
sub _show { return defined $_[0] ? "'$_[0]'" : 'NULL' }
sub _die { die $_[0] . ': ' . $_[1] . "\n" }
1;
