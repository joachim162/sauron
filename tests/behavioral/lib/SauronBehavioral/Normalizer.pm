package SauronBehavioral::Normalizer;
use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(
  normalize_db_snapshot
  normalize_serial
  normalize_observation
);

use POSIX qw(strftime);

our $START;

my %TIMESTAMP_COLUMNS = map { $_ => 1 } qw(
  cdate mdate rdate serial_date lastrun date
);

my %FIXED_SEED_TIMESTAMPS = (
  1700000000 => 1,
);

my %FIXED_SEED_SERIALS = (
  '1999123001' => 1,
  '2025010101' => 1,
);

sub normalize_serial {
  my ($serial) = @_;
  return $serial unless defined $serial;

  my $trimmed = $serial;
  $trimmed =~ s/^\s+|\s+$//g;
  return $trimmed if $FIXED_SEED_SERIALS{$trimmed};

  # Sauron::Util::new_serial() generates YYYYMMDDHH (incrementing if <= prev).
  # Normalize current-day auto-generated serials so golden snapshots stay valid
  # across hours and calendar days while preserving unbumped vs bumped detection.
  my $end = time;
  for my $t (($START // $end), $end) {
    my $generated = strftime('%Y%m%d%H', localtime($t));
    return '<AUTO_SERIAL>' if $trimmed eq $generated && $trimmed > 2025010101;
  }
  die "Unexpected serial '$trimmed' outside fixture values and observation clock window\n";
}

sub normalize_db_snapshot {
  my ($snap) = @_;
  return {} unless ref $snap eq 'HASH';

  my %out;
  for my $table (sort keys %$snap) {
    my $rows = $snap->{$table};
    next unless ref $rows eq 'ARRAY';

    my @norm_rows;
    for my $row (@$rows) {
      my %rec = %$row;

      # Normalize dynamic epoch timestamps while preserving presence vs absence
      # and keeping deterministic seed timestamps intact.
      for my $col (keys %rec) {
        if ($TIMESTAMP_COLUMNS{$col} && defined $rec{$col} && $rec{$col} =~ /^\d+$/) {
          if ($rec{$col} > 0 && !$FIXED_SEED_TIMESTAMPS{$rec{$col}}) {
            my $end = time;
            die "Invalid $table.$col timestamp $rec{$col} outside observation window\n"
              unless $rec{$col} >= ($START // $end) && $rec{$col} <= $end;
            $rec{$col} = '<TIMESTAMP>';
          }
        }
      }

      # Legacy CGI login updates users.last and users.last_from on the login
      # user whereas REST API login does not. Normalize unconditionally for
      # the synthetic test login account only; other users remain strict.
      if ($table eq 'users' && ($rec{username} // '') eq 'admin') {
        $rec{last}      = '<LOGIN_LAST>';
        $rec{last_from} = '<LOGIN_FROM>';
      }

      # History table session ID comes from CGI utmp counter; normalize value
      # while preserving presence. Also sort Perl-hash-ordered "Changes: ..."
      # items in history.info so hash seed randomization does not cause flakes.
      if ($table eq 'history') {
        if (defined $rec{sid} && $rec{sid} =~ /^\d+$/ && $rec{sid} > 0) {
          $rec{sid} = '<SID>';
        }
        if (defined $rec{info} && $rec{info} =~ /^(.*\|\s*Changes:\s*)(.+)$/) {
          my ($prefix, $changes) = ($1, $2);
          my @items = sort split(/,\s*/, $changes);
          $rec{info} = $prefix . join(', ', @items);
        }
      }

      # Normalize auto-generated YYYYMMDDnn serials to <TODAY>nn so golden
      # master snapshots remain stable across calendar days while still
      # detecting serial counter bugs.
      if ($table eq 'zones' && exists $rec{serial}) {
        $rec{serial} = normalize_serial($rec{serial});
      }

      push @norm_rows, \%rec;
    }

    $out{$table} = \@norm_rows;
  }

  return \%out;
}

sub _normalize_serial_guard {
  my ($bind) = @_;
  for my $map (qw(zones after_zones)) {
    for my $zone (values %{$bind->{serial_guard}{$map} // {}}) {
      my ($normalized) = @{normalize_db_snapshot({ zones => [$zone] })->{zones}};
      $zone->{serial} = normalize_serial($zone->{serial}) if defined $zone->{serial};
      $zone->{serial_date} = $normalized->{serial_date};
    }
  }
}

my %DYNAMIC_RESPONSE_TIMES = map { $_ => 1 } qw(cdate mdate serial_date rdate cdate_str mdate_str dhcp_date dhcp_date_str);

sub _normalize_response_values {
  my ($value, $field) = @_;
  if (ref $value eq 'HASH') {
    for my $key (keys %$value) {
      if ($DYNAMIC_RESPONSE_TIMES{$key}) {
        if (defined $value->{$key} && $value->{$key} =~ /^\d+$/) {
          $value->{$key} = normalize_db_snapshot({ row => [{$key => $value->{$key}}] })->{row}[0]{$key};
        } elsif (defined $value->{$key} && length $value->{$key}) {
          $value->{$key} = '<DYNAMIC_TIME>';
        }
      } elsif (defined($field) && $field eq 'zone' && $key eq 'serial' && defined $value->{$key}) {
        $value->{$key} = normalize_serial($value->{$key});
      } else {
        _normalize_response_values($value->{$key}, $key);
      }
    }
  } elsif (ref $value eq 'ARRAY') {
    _normalize_response_values($_, $field) for @$value;
  }
}

sub normalize_responses {
  my ($steps) = @_;
  _normalize_response_values($_->{response}, undef) for grep { $_->{response} } @$steps;
}

sub normalize_observation {
  my ($obs) = @_;
  normalize_responses($obs->{steps} // []);
  _normalize_serial_guard($obs->{bind} // {});
  return {
    steps => $obs->{steps} // [],
    db    => normalize_db_snapshot($obs->{db} // {}),
    bind  => $obs->{bind} // {},
  };
}

1;
