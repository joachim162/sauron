package SauronBehavioral::Config;
use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(load_behavioral_config);

use FindBin;
use Cwd qw(abs_path);

sub load_behavioral_config {
  my (%overrides) = @_;

  my $base_dir = $ENV{BEHAVIORAL_BASE_DIR}
    || abs_path("$FindBin::Bin/..")
    || '/srv/sauron/tests/behavioral';

  my %cfg = (
    base_dir      => $base_dir,
    fixture_sql   => $ENV{BEHAVIORAL_FIXTURE_SQL}   || "$base_dir/fixtures/base_seed.sql",
    expected_dir  => $ENV{BEHAVIORAL_EXPECTED_DIR}  || "$base_dir/expected",
    report_dir    => $ENV{BEHAVIORAL_REPORT_DIR}    || '/reports',
    sauron_bin    => $ENV{SAURON_BIN}               || '/usr/local/sauron/sauron',
    checkconf_bin => $ENV{NAMED_CHECKCONF_BIN}      || '/usr/bin/named-checkconf',
    checkzone_bin => $ENV{NAMED_CHECKZONE_BIN}      || '/usr/bin/named-checkzone',

    db_host       => $ENV{SAURON_DB_HOST}           || 'postgres',
    db_port       => $ENV{SAURON_DB_PORT}           || '5432',
    db_user       => $ENV{SAURON_DB_USER}           || 'sauron_test',
    db_password   => $ENV{SAURON_DB_PASSWORD}       || 'sauron_test_pass',
    legacy_db     => $ENV{SAURON_LEGACY_DB}         || 'sauron_legacy',
    api_db        => $ENV{SAURON_API_DB}            || 'sauron_api',

    legacy_url    => $ENV{SAURON_LEGACY_URL}        || 'http://legacy-cgi/cgi-bin/sauron.cgi',
    api_url       => $ENV{SAURON_API_URL}           || 'http://rest-api:3000/api/v1',
    admin_user    => $ENV{SAURON_ADMIN_USER}        || 'admin',
    admin_email   => $ENV{SAURON_ADMIN_EMAIL}       || 'admin@example.test',
    admin_pass    => $ENV{SAURON_ADMIN_PASS}        || 'admin',
    default_server => 'test-srv',
    default_zone   => 'example.test',

    mode          => $ENV{BEHAVIORAL_MODE}          || 'all',
    scenarios     => $ENV{BEHAVIORAL_SCENARIOS}     || '',
    update_golden => ($ENV{BEHAVIORAL_UPDATE_GOLDEN} // '0') eq '1' ? 1 : 0,
    strict_known  => ($ENV{BEHAVIORAL_STRICT_KNOWN}  // '0') eq '1' ? 1 : 0,
    git_rev       => $ENV{BEHAVIORAL_GIT_REV}       || 'working-tree',
    capture_file  => $ENV{BEHAVIORAL_CAPTURE_FILE}  || '',
    target_path   => $ENV{BEHAVIORAL_TARGET_PATH}   || '',
    %overrides,
  );

  return \%cfg;
}

1;
