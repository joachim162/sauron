package SauronBehavioral::Observation;
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(validate_observation required_columns);
use JSON::PP;
use File::Basename qw(dirname);
use SauronBehavioral::ResponseContract qw(validate_rest_response);
use SauronBehavioral::Normalizer qw(normalize_serial);
my $columns;
sub required_columns {
  return $columns if $columns;
  my $path = dirname(__FILE__) . '/../../fixtures/columns.json';
  open(my $fh, '<:raw', $path) or die "Cannot read $path: $!";
  local $/;
  return $columns = decode_json(<$fh>);
}

sub validate_observation {
  my ($sc, $path, $obs) = @_;
  my $label = "$sc->{id} ($path)";
  die "$label: missing observation\n" unless ref($obs) eq 'HASH';
  die "$label: $obs->{infra_error}\n" if $obs->{infra_error};
  die "$label: invalid observation version\n" unless ($obs->{schema_version} // 0) == 3;
  die "$label: missing steps\n" unless ref($obs->{steps}) eq 'ARRAY';
  for my $i (0 .. $#{$sc->{steps}}) {
    my $op = $sc->{steps}[$i]{op};
    my $s = $obs->{steps}[$i] // {};
    die "$label: missing or wrong step $i ($op)\n" unless ($s->{op} // '') eq $op;
    my $expect = $sc->{rejection_status} ? 'rejected' : 'ok';
    die "$label step $i $op: expected $expect, got " . ($s->{outcome} // 'missing') . "\n"
      unless ($s->{outcome} // '') eq $expect && $s->{supported} && defined($s->{ok}) && !!$s->{ok} == ($expect eq 'ok');
    if ($path eq 'legacy') {
      die "$label $op: missing CGI HTTP response\n" unless ($s->{http_status} // 0) == 200;
      if ($sc->{legacy_error}) {
        die "$label $op: missing expected CGI rejection '$sc->{legacy_error}'\n"
          unless grep { $_ eq $sc->{legacy_error} } @{$s->{response}{errors} // []};
      }
    } else {
      my $status = $sc->{rejection_status} // ($op =~ /\.delete$/ ? 204 : $op =~ /\.create$/ ? 201 : 200);
      die "$label $op http_status: expected $status, got " . ($s->{http_status} // 'missing') . "\n"
        unless ($s->{http_status} // 0) == $status;
      die "$label $op: missing response fields\n" unless ref($s->{response}) eq 'HASH' &&
        ($status == 204 || ($status >= 400 ? @{$s->{response}{errors} // []} : defined $s->{response}{id}));
      validate_rest_response("$label $op", $op, $sc->{steps}[$i]{params} // {}, $s, $obs, $status);
    }
  }
  die "$label: unexpected step count\n" unless @{$sc->{steps}} == @{$obs->{steps}};
  my $db = $obs->{db};
  my $schema = required_columns();
  for my $table (keys %$schema) {
    die "$label: missing DB table $table\n" unless ref($db->{$table}) eq 'ARRAY';
    for my $row (@{$db->{$table}}) {
      for (@{$schema->{$table}}) { die "$label: missing column $table.$_\n" unless exists $row->{$_} }
    }
  }
  die "$label: missing fixture server\n" unless grep { ($_->{name} // '') eq $sc->{server} } @{$db->{servers}};
  my $b = $obs->{bind};
  my $guard = $b->{serial_guard};
  die "$label: missing or failed --noupdateserial guard\n" unless ref($guard) eq 'HASH'
    && ($guard->{version} // 0) == 1 && $guard->{ok}
    && ref($guard->{zones}) eq 'HASH' && ref($guard->{after_zones}) eq 'HASH';
  for my $map (qw(zones after_zones)) {
    for my $zone (values %{$guard->{$map}}) {
      die "$label: incomplete serial guard evidence ($map)\n" unless ref($zone) eq 'HASH'
        && !grep { !exists $zone->{$_} } qw(id name serial serial_date);
    }
  }
  eval {
    require SauronBehavioral::SerialGuard;
    SauronBehavioral::SerialGuard::assert_serials_unchanged($guard->{zones}, $guard->{after_zones});
    1
  } or die "$label: invalid serial guard: $@";
  for ('example.test','10.10.in-addr.arpa', @{$sc->{extra_zones} // []}) {
    for my $field (qw(id serial serial_date)) {
      die "$label: missing serial guard for $_.$field\n"
        unless exists $guard->{zones}{$_} && exists $guard->{zones}{$_}{$field};
    }
  }
  for (qw(generator_ok checkconf_ok)) { die "$label: BIND $_ unsuccessful\n" unless ($b->{$_} // 0) == 1 }
  die "$label: missing or unsuccessful generator_rc\n" unless defined($b->{generator_rc}) && $b->{generator_rc} == 0;
  die "$label: missing named.conf directives\n" unless @{$b->{named_conf} // []};
  my %files = map { $_ => 1 } @{$b->{files} // []};
  for ('named.conf','named.ca', map { "$_.zone" } ('example.test','10.10.in-addr.arpa', @{$sc->{extra_zones} // []})) {
    die "$label: missing generated $_\n" unless $files{$_};
  }
  for my $file (keys %files) {
    if ($file =~ /\.zone$/) {
      my $z = $b->{zones}{$file};
      die "$label: missing/invalid parsed $file\n" unless ref($z) eq 'HASH' && $z->{checkzone_ok} &&
        ($z->{file} // '') eq $file && defined($z->{default_ttl}) && defined($z->{soa}{ttl}) && ref($z->{records}) eq 'ARRAY' && @{$z->{records}};
      for (qw(owner class mname rname serial refresh retry expire minimum)) {
        die "$label $file: missing SOA.$_\n" unless defined $z->{soa}{$_};
      }
      for my $rr (@{$z->{records}}) {
        for (qw(owner ttl class type rdata)) { die "$label $file: missing RR $_\n" unless defined $rr->{$_} }
      }
    } elsif ($file ne 'named.conf') {
      die "$label: no content digest for $file\n" unless ($b->{other_sha256}{$file} // '') =~ /^[0-9a-f]{64}$/;
    }
  }
  for (keys %{$b->{zones}}, keys %{$b->{other_sha256}}) { die "$label: unlisted output $_\n" unless $files{$_} }
  return 1;
}
1;
