package SauronBehavioral::DB;
use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(
  connect_db
  reset_database
  snapshot_db
  excluded_tables
);

use DBI;

# Tables explicitly excluded from behavioral DB snapshots with justification:
# - utmp, lastlog: legacy CGI session & login audit plumbing (CGI-only)
# - bff_sessions, personal_access_tokens: REST API auth plumbing (API-only)
# - settings, root_servers, ether_info, hinfo_hw, hinfo_sw, leases, news:
#   static environment/reference tables not mutated by domain scenarios
my %EXCLUDED_TABLES = (
  utmp                   => 'Legacy CGI session table (API uses bff_sessions)',
  lastlog                => 'Legacy CGI login log (not written by REST API)',
  bff_sessions           => 'REST API cookie session table (CGI uses utmp)',
  personal_access_tokens => 'REST API PAT table (auth plumbing only)',
  settings               => 'Static schema metadata (dbversion)',
  root_servers           => 'Static synthetic root hints reference data',
  ether_info             => 'Static OUI vendor table',
  hinfo_hw               => 'Static HINFO hardware lookup table',
  hinfo_sw               => 'Static HINFO software lookup table',
  leases                 => 'External DHCP lease import table',
  news                   => 'Static MOTD table',
);

# Parent/virtual inheritance tables in Sauron schema that should never be
# snapshotted directly (child tables already carry their inherited columns).
my %VIRTUAL_PARENT_TABLES = map { $_ => 1 } qw(common_fields pokemon);

sub excluded_tables {
  return { %EXCLUDED_TABLES };
}

sub connect_db {
  my ($cfg, $dbname) = @_;
  my $dsn = sprintf('dbi:Pg:dbname=%s;host=%s;port=%s',
    $dbname, $cfg->{db_host}, $cfg->{db_port});

  my $dbh = DBI->connect($dsn, $cfg->{db_user}, $cfg->{db_password}, {
    RaiseError     => 1,
    PrintError     => 0,
    AutoCommit     => 1,
    pg_enable_utf8 => 1,
  }) or die "DB connect failed ($dsn): $DBI::errstr\n";

  $dbh->do("SET client_encoding TO 'UTF8'");
  return $dbh;
}

sub reset_database {
  my ($cfg, $dbname, $extra_sql) = @_;

  my $dbh = connect_db($cfg, $dbname);

  my $tables = $dbh->selectcol_arrayref(q{
    SELECT tablename
    FROM pg_tables
    WHERE schemaname = 'public'
    ORDER BY tablename
  });

  my @to_truncate = grep { !$VIRTUAL_PARENT_TABLES{$_} } @$tables;
  if (@to_truncate) {
    my $quoted = join(', ', map { $dbh->quote_identifier($_) } @to_truncate);
    $dbh->do("TRUNCATE TABLE $quoted RESTART IDENTITY CASCADE");
  }
  $dbh->disconnect;

  _run_psql_file($cfg, $dbname, $cfg->{fixture_sql});

  if (defined $extra_sql && $extra_sql ne '') {
    _run_psql_string($cfg, $dbname, $extra_sql);
  }

  return 1;
}

sub snapshot_db {
  my ($dbh) = @_;

  my $tables = $dbh->selectcol_arrayref(q{
    SELECT tablename
    FROM pg_tables
    WHERE schemaname = 'public'
    ORDER BY tablename
  });

  my %snapshot;
  for my $table (@$tables) {
    next if $EXCLUDED_TABLES{$table} || $VIRTUAL_PARENT_TABLES{$table};

    my $cols = $dbh->selectcol_arrayref(q{
      SELECT column_name
      FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = ?
      ORDER BY ordinal_position
    }, undef, $table);
    next unless $cols && @$cols;

    my %col_set = map { $_ => 1 } @$cols;
    my @order_cols;
    if ($col_set{id}) {
      @order_cols = ('id');
    } else {
      @order_cols = @$cols;
    }

    my $qtable = $dbh->quote_identifier($table);
    my $qcols  = join(', ', map { $dbh->quote_identifier($_) } @$cols);
    my $qorder = join(', ', map { $dbh->quote_identifier($_) . ' ASC NULLS FIRST' } @order_cols);

    my $sth = $dbh->prepare("SELECT $qcols FROM $qtable ORDER BY $qorder");
    $sth->execute;
    my $types = $sth->{TYPE};

    my @rows;
    while (my $row = $sth->fetchrow_arrayref) {
      my %rec;
      for my $i (0 .. $#$cols) {
        my $col = $cols->[$i];
        my $val = $row->[$i];
        if (defined $val && defined $types->[$i] && $types->[$i] == 16) {
          $val = $val ? 't' : 'f';
        }
        $rec{$col} = $val;
      }
      push @rows, \%rec;
    }
    $sth->finish;

    $snapshot{$table} = \@rows if @rows;
  }

  return \%snapshot;
}

sub _run_psql_file {
  my ($cfg, $dbname, $file) = @_;
  die "Fixture SQL file not found: $file\n" unless -r $file;

  local %ENV = (
    %ENV,
    PGHOST     => $cfg->{db_host},
    PGPORT     => $cfg->{db_port},
    PGUSER     => $cfg->{db_user},
    PGPASSWORD => $cfg->{db_password},
    PGDATABASE => $dbname,
  );

  my @cmd = ('psql', '-q', '-v', 'ON_ERROR_STOP=1', '-f', $file);
  my $out = _run_cmd(\@cmd);
  die "psql failed loading $file into $dbname:\n$out\n" if $? != 0;
}

sub _run_psql_string {
  my ($cfg, $dbname, $sql) = @_;

  local %ENV = (
    %ENV,
    PGHOST     => $cfg->{db_host},
    PGPORT     => $cfg->{db_port},
    PGUSER     => $cfg->{db_user},
    PGPASSWORD => $cfg->{db_password},
    PGDATABASE => $dbname,
  );

  my @cmd = ('psql', '-q', '-v', 'ON_ERROR_STOP=1', '-c', $sql);
  my $out = _run_cmd(\@cmd);
  die "psql failed executing extra SQL in $dbname:\n$out\n" if $? != 0;
}

sub _run_cmd {
  my ($cmd) = @_;
  open(my $fh, '-|', @$cmd) or die "Cannot exec @$cmd: $!\n";
  local $/;
  my $out = <$fh> // '';
  close($fh);
  return $out;
}

1;
