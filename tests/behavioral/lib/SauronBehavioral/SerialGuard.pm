package SauronBehavioral::SerialGuard;
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(assert_zone_serial_guard assert_serials_unchanged);
use JSON::PP ();
use SauronBehavioral::DB qw(connect_db);
use Time::HiRes qw(sleep);

sub assert_zone_serial_guard {
  my ($cfg, $db, $generate, $reader) = @_;
  die "Serial guard requires the generator callback\n" unless ref($generate) eq 'CODE';
  $reader ||= \&_regions;
  my $before = eval { $reader->($cfg, $db) };
  die "Serial guard query before generator failed (db=$db): $@" if $@;
  eval { $generate->(); 1 } or die "Serial guard generator invocation failed (db=$db): $@";
  sleep 1;
  my $after = eval { $reader->($cfg, $db) };
  die "Serial guard query after generator failed (db=$db): $@" if $@;
  assert_serials_unchanged($before, $after);
  return { version => 1, ok => JSON::PP::true, zones => $before, after_zones => $after };
}

sub assert_serials_unchanged {
  my ($before, $after) = @_;
  die "Serial guard requires two zone maps\n" unless ref($before) eq 'HASH' && ref($after) eq 'HASH' && %$before;
  my %names = map { $_ => 1 } (keys %$before, keys %$after);
  for my $name (sort { $a cmp $b } keys %names) {
    die "Serial guard zone '$name' was added or removed\n" unless exists($before->{$name}) && exists($after->{$name});
    for my $field (qw(id serial serial_date)) {
      next if !exists($before->{$name}{$field}) && !exists($after->{$name}{$field});
      die "Serial guard missing zone '$name' field '$field'\n"
        unless exists($before->{$name}{$field}) && exists($after->{$name}{$field});
      my $same = defined($before->{$name}{$field}) == defined($after->{$name}{$field});
      $same &&= $before->{$name}{$field} eq $after->{$name}{$field} if defined $before->{$name}{$field};
      die "--noupdateserial changed zone '$name' $field: "
        . _shown($before->{$name}{$field}) . ' -> ' . _shown($after->{$name}{$field}) . "\n" unless $same;
    }
  }
  return 1;
}

sub _regions {
  my ($cfg, $db, $delay_sql) = @_;
  my $dbh = connect_db($cfg, $db);
  my $sql = 'SELECT id,name,serial,serial_date FROM zones ORDER BY name';
  $sql = "SELECT pg_sleep(0.5) AS delay, q.* FROM ($sql) q" if $delay_sql;
  my $rows = $dbh->selectall_arrayref($sql, { Slice => {} });
  $dbh->disconnect;
  die "Serial guard returned no zones\n" unless ref($rows) eq 'ARRAY' && @$rows;
  my %map;
  for my $row (@$rows) {
    for (qw(id name serial serial_date)) { die "Serial guard omitted '$_' for " . ($row->{name} // '<unknown>') . "\n" unless exists $row->{$_} }
    die "Duplicate zone name $row->{name}\n" if $map{$row->{name}};
    $map{$row->{name}} = $row;
  }
  return \%map;
}

sub _shown { return defined $_[0] ? "'$_[0]'" : 'NULL' }
1;
