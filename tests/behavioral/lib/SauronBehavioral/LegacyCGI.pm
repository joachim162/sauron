package SauronBehavioral::LegacyCGI;
use strict;
use warnings;

use Mojo::UserAgent;
use Mojo::DOM;
use Mojo::URL;
use SauronBehavioral::DB qw(connect_db);

my %HOST_TYPE_CODE = (
  misc        => 0,
  host        => 1,
  delegation  => 2,
  mx          => 3,
  alias       => 4,
  printer     => 5,
  glue        => 6,
  alias_arec  => 7,
  srv         => 8,
  dhcp_only   => 9,
  zone        => 10,
  sshfp       => 11,
  tlsa        => 12,
  txt         => 13,
  naptr       => 14,
  caa         => 15,
  reservation => 101,
);

sub new {
  my ($class, %args) = @_;
  my $cfg = $args{cfg} or die "cfg required\n";
  my $ua = Mojo::UserAgent->new;
  $ua->max_redirects(5);
  $ua->request_timeout(30);

  return bless {
    cfg        => $cfg,
    ua         => $ua,
    logged_in  => 0,
    cur_server => '',
    cur_zone   => '',
  }, $class;
}

sub login {
  my ($self) = @_;
  my $cfg = $self->{cfg};
  my $url = $cfg->{legacy_url};

  # Step 1: initial GET acquires the sauron-<SERVER_ID> session cookie
  my $tx1 = $self->{ua}->get($url);
  my $res1 = $tx1->result;
  die "LegacyCGI initial GET failed: " . $res1->code . "\n"
    unless $res1->is_success;

  # Step 2: submit login credentials
  my $tx2 = $self->{ua}->post($url => form => {
    login      => 'yes',
    login_name => $cfg->{admin_user},
    login_pwd  => $cfg->{admin_pass},
    submit     => 'Login',
  });
  my $res2 = $tx2->result;
  die "LegacyCGI login POST failed: " . $res2->code . "\n"
    unless $res2->is_success;

  my $body = $res2->body;
  die "LegacyCGI login did not succeed:\n" . _extract_alerts_text($body) . "\n"
    unless $body =~ /Login ok\./i;

  $self->{logged_in}  = 1;
  $self->{cur_server} = '';
  $self->{cur_zone}   = '';
  return 1;
}

sub execute_step {
  my ($self, $step) = @_;
  $self->login unless $self->{logged_in};

  my $op     = $step->{op}     or die "step missing 'op'\n";
  my $params = $step->{params} // {};

  my %dispatch = (
    'host.create'  => \&_op_host_create,
    'host.update'  => \&_op_host_update,
    'host.delete'  => \&_op_host_delete,
    'host.disable' => \&_op_host_disable,
    'zone.create'  => \&_op_zone_create,
    'zone.update'  => \&_op_zone_update,
    'net.create'   => \&_op_net_create,
    'acl.create'   => \&_op_acl_create,
    'acl.delete'   => \&_op_acl_delete,
    'vlan.delete'  => \&_op_vlan_delete,
  );

  my $handler = $dispatch{$op};
  unless ($handler) {
    return {
      supported => 0,
      ok        => 0,
      outcome   => 'unsupported',
      reason    => "LegacyCGI adapter does not implement '$op'",
    };
  }

  return $handler->($self, $params);
}

# ---------------------------------------------------------------------------
# Context selection helpers
# ---------------------------------------------------------------------------

sub _ensure_server {
  my ($self, $server_name) = @_;
  $server_name ||= $self->{cfg}{default_server};
  return 1 if $self->{cur_server} eq $server_name;

  my $sid = $self->_lookup_scalar(
    'SELECT id FROM servers WHERE name = ?', $server_name
  );
  die "LegacyCGI: server '$server_name' not found in DB\n" unless defined $sid;

  my $tx = $self->{ua}->post($self->{cfg}{legacy_url} => form => {
    menu                 => 'servers',
    server_list          => $sid,
    server_select_submit => 'Select server',
  });
  die "LegacyCGI select server failed: " . $tx->result->code . "\n"
    unless $tx->result->is_success;

  $self->{cur_server} = $server_name;
  $self->{cur_zone}   = '';
  return $sid;
}

sub _ensure_zone {
  my ($self, $server_name, $zone_name) = @_;
  $server_name ||= $self->{cfg}{default_server};
  $zone_name   ||= $self->{cfg}{default_zone};

  $self->_ensure_server($server_name);
  return 1 if $self->{cur_zone} eq $zone_name;

  my $u = Mojo::URL->new($self->{cfg}{legacy_url})->query(
    menu          => 'zones',
    selected_zone => $zone_name,
  );
  my $tx = $self->{ua}->get($u);
  die "LegacyCGI select zone failed: " . $tx->result->code . "\n"
    unless $tx->result->is_success;

  $self->{cur_zone} = $zone_name;
  return 1;
}

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

sub _op_host_create {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $zone   = $p->{zone}   || $self->{cfg}{default_zone};
  $self->_ensure_zone($server, $zone);

  my $type_slug = $p->{type} // 'host';
  my $type_code = $HOST_TYPE_CODE{$type_slug};
  die "Unknown host type slug '$type_slug'\n" unless defined $type_code;

  my $form = $self->_get_form({
    menu => 'hosts',
    sub  => 'add',
    type => $type_code,
  }, 'addhost_submit');

  $form->{menu}           = 'hosts';
  $form->{sub}            = 'add';
  $form->{type}           = $type_code;
  $form->{addhost_domain} = $p->{hostname} // '';

  if (defined $p->{ttl}) {
    $form->{addhost_ttl} = $p->{ttl};
  }
  if (defined $p->{comment}) {
    $form->{addhost_comment} = $p->{comment};
  }
  if (defined $p->{info}) {
    $form->{addhost_info} = $p->{info};
  }
  if (defined $p->{ether}) {
    $form->{addhost_ether} = $p->{ether};
  }
  if (defined $p->{grp}) {
    $form->{addhost_grp} = $p->{grp};
  }
  if (defined $p->{cname_txt}) {
    $form->{addhost_cname_txt} = $p->{cname_txt};
  }

  if ($type_code == 1 || $type_code == 101) {
    if ($p->{net}) {
      $form->{addhost_net} = $p->{net};
      $form->{addhost_ip}  = '';
    } else {
      $form->{addhost_net} = 'MANUAL';
      $form->{addhost_ip}  = ($p->{ips} && @{$p->{ips}}) ? $p->{ips}[0]{ip} : '';
    }
  } elsif ($type_code == 13 && $p->{txt_l}) {
    my $rows = $p->{txt_l};
    $form->{addhost_txt_l_count} = scalar(@$rows);
    for my $i (0 .. $#$rows) {
      my $j = $i + 1;
      $form->{"addhost_txt_l_${j}_id"} = '';
      $form->{"addhost_txt_l_${j}_1"}  = $rows->[$i]{txt}     // '';
      $form->{"addhost_txt_l_${j}_2"}  = $rows->[$i]{comment} // '';
    }
  }

  $form->{addhost_submit} = 'Create';
  return $self->_post_and_classify($form, qr/Host added successfully/i);
}

sub _op_host_update {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $zone   = $p->{zone}   || $self->{cfg}{default_zone};
  $self->_ensure_zone($server, $zone);

  my $hid = $self->_lookup_host_id($server, $zone, $p->{hostname});
  unless (defined $hid) {
    return {
      supported => 1,
      ok        => 0,
      outcome   => 'rejected',
      errors    => ["Host '$p->{hostname}' not found"],
    };
  }

  my $form = $self->_get_form({
    menu => 'hosts',
    sub  => 'Edit',
    h_id => $hid,
  }, 'h_submit');

  $form->{menu} = 'hosts';
  $form->{sub}  = 'Edit';
  $form->{h_id} = $hid;

  $form->{h_ttl}     = $p->{ttl}     if exists $p->{ttl};
  $form->{h_comment} = $p->{comment} if exists $p->{comment};
  $form->{h_info}    = $p->{info}    if exists $p->{info};
  $form->{h_ether}   = $p->{ether}   if exists $p->{ether};

  if ($p->{ips} && ref $p->{ips} eq 'ARRAY') {
    # Replace existing IP entries while preserving row 1 id when present
    my $existing_count = $form->{h_ip_count} // 0;
    my $new_rows = $p->{ips};
    my $max = $existing_count > scalar(@$new_rows) ? $existing_count : scalar(@$new_rows);
    $form->{h_ip_count} = $max;
    for my $j (1 .. $max) {
      if ($j <= scalar(@$new_rows)) {
        my $r = $new_rows->[$j - 1];
        $form->{"h_ip_${j}_1"} = $r->{ip};
        $form->{"h_ip_${j}_2"} = ($r->{reverse} // 1) ? 't' : 'f';
        $form->{"h_ip_${j}_3"} = ($r->{forward} // 1) ? 't' : 'f';
        delete $form->{"h_ip_${j}_del"};
      } else {
        $form->{"h_ip_${j}_del"} = 'on';
      }
    }
  }

  $form->{h_submit} = 'Apply';
  return $self->_post_and_classify($form, qr/Host record successfully updated/i);
}

sub _op_host_delete {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $zone   = $p->{zone}   || $self->{cfg}{default_zone};
  $self->_ensure_zone($server, $zone);

  my $hid = $self->_lookup_host_id($server, $zone, $p->{hostname});
  unless (defined $hid) {
    return {
      supported => 1,
      ok        => 0,
      outcome   => 'rejected',
      errors    => ["Host '$p->{hostname}' not found"],
    };
  }

  my $form = {
    menu      => 'hosts',
    sub       => 'Delete',
    h_id      => $hid,
    h_confirm => 'Delete',
  };
  return $self->_post_and_classify($form, qr/Host record successfully deleted/i);
}

sub _op_host_disable {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $zone   = $p->{zone}   || $self->{cfg}{default_zone};
  $self->_ensure_zone($server, $zone);

  my $hid = $self->_lookup_host_id($server, $zone, $p->{hostname});
  unless (defined $hid) {
    return {
      supported => 1,
      ok        => 0,
      outcome   => 'rejected',
      errors    => ["Host '$p->{hostname}' not found"],
    };
  }

  my $u = Mojo::URL->new($self->{cfg}{legacy_url})->query(
    menu => 'hosts',
    sub  => 'Disable',
    h_id => $hid,
  );
  my $tx = $self->{ua}->get($u);
  return _classify_response($tx->result, qr/Host disabled/i);
}

sub _op_zone_create {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  $self->_ensure_server($server);

  my $form = $self->_get_form({
    menu => 'zones',
    sub  => 'add',
  }, 'add_submit');

  $form->{menu}            = 'zones';
  $form->{sub}             = 'add';
  $form->{addzone_name}    = $p->{name}    // '';
  $form->{addzone_type}    = $p->{type}    // 'M';
  $form->{addzone_reverse} = ($p->{reverse} ? 't' : 'f');
  $form->{addzone_comment} = $p->{comment} // '';
  $form->{add_submit}      = 'Create Zone';

  # Zone creation in Sauron::CGI::Zones does not emit success1(), instead it
  # immediately displays the created zone record (heading "Zone:" / table)
  # unless an error alert is shown.
  my $res = $self->_post_and_classify($form, undef);
  if ($res->{ok}) {
    $self->{cur_zone} = '';
  }
  return $res;
}

sub _op_zone_update {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $zone   = $p->{zone}   || $self->{cfg}{default_zone};
  $self->_ensure_zone($server, $zone);

  my $form = $self->_get_form({
    menu => 'zones',
    sub  => 'Edit',
  }, 'zn_submit');

  $form->{menu} = 'zones';
  $form->{sub}  = 'Edit';
  $form->{zn_ttl}     = $p->{ttl}     if exists $p->{ttl};
  $form->{zn_comment} = $p->{comment} if exists $p->{comment};
  $form->{zn_submit}  = 'Apply';

  return $self->_post_and_classify($form, qr/Zone record successfully updated/i);
}

sub _op_net_create {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  $self->_ensure_server($server);

  my $sub = 'addnet';
  if ($p->{subnet} && $p->{dummy}) {
    $sub = 'addvsub';
  } elsif ($p->{subnet}) {
    $sub = 'addsub';
  }

  my $form = $self->_get_form({
    menu => 'nets',
    sub  => $sub,
  }, 'addnet_submit');

  $form->{menu}           = 'nets';
  $form->{sub}            = $sub;
  $form->{addnet_netname} = $p->{netname} // '';
  $form->{addnet_name}    = $p->{name}    // '';
  $form->{addnet_net}     = $p->{net}     // '';
  $form->{addnet_comment} = $p->{comment} // '';
  $form->{addnet_submit}  = 'Create';

  return $self->_post_and_classify($form, qr/record successfully added/i);
}

sub _op_acl_create {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  $self->_ensure_server($server);

  my $form = $self->_get_form({
    menu => 'acls',
    sub  => 'addacl',
  }, 'add_submit');

  $form->{menu}        = 'acls';
  $form->{sub}         = 'addacl';
  $form->{add_name}    = $p->{name}    // '';
  $form->{add_comment} = $p->{comment} // '';

  my $rules = $p->{acl} // [];
  $form->{add_acl_count} = scalar(@$rules);
  for my $i (0 .. $#$rules) {
    my $j = $i + 1;
    my $r = $rules->[$i];
    my $mode = $r->{mode} // 0;
    $form->{"add_acl_${j}_id"} = '';
    $form->{"add_acl_${j}_1"}  = $mode;
    $form->{"add_acl_${j}_2"}  = ($mode == 0 ? ($r->{ip} // '') : '');
    $form->{"add_acl_${j}_3"}  = ($mode == 1 ? ($r->{acl} // -1) : -1);
    $form->{"add_acl_${j}_4"}  = ($mode == 2 ? ($r->{tkey} // -1) : -1);
    $form->{"add_acl_${j}_5"}  = $r->{op} // 0;
    $form->{"add_acl_${j}_6"}  = $r->{comment} // '';
  }

  $form->{add_submit} = 'Create ACL';
  return $self->_post_and_classify($form, qr/ACL record successfully added/i);
}

sub _op_acl_delete {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  $self->_ensure_server($server);

  my $sid = $self->_lookup_scalar('SELECT id FROM servers WHERE name = ?', $server);
  my $acl_id = $self->_lookup_scalar(
    'SELECT id FROM acls WHERE server = ? AND name = ?', $sid, $p->{name}
  );
  unless (defined $acl_id) {
    return {
      supported => 1,
      ok        => 0,
      outcome   => 'rejected',
      errors    => ["ACL '$p->{name}' not found"],
    };
  }

  my $form = {
    menu        => 'acls',
    sub         => 'Delete',
    acl_id      => $acl_id,
    acl_confirm => 'Delete',
    acl_new     => defined $p->{reassign_to} ? $p->{reassign_to} : -1,
  };
  return $self->_post_and_classify($form, qr/ACL successfully removed/i);
}

sub _op_vlan_delete {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  $self->_ensure_server($server);

  my $sid = $self->_lookup_scalar('SELECT id FROM servers WHERE name = ?', $server);
  my $vlan_id = $self->_lookup_scalar(
    'SELECT id FROM vlans WHERE server = ? AND name = ?', $sid, $p->{name}
  );
  unless (defined $vlan_id) {
    return {
      supported => 1,
      ok        => 0,
      outcome   => 'rejected',
      errors    => ["VLAN '$p->{name}' not found"],
    };
  }

  my $form = {
    menu         => 'nets',
    sub          => 'Delete',
    vlan_id      => $vlan_id,
    vlan_confirm => 'Delete',
  };
  return $self->_post_and_classify($form, qr/VLAN record successfully deleted/i);
}

# ---------------------------------------------------------------------------
# Internal HTTP / HTML / DB helpers
# ---------------------------------------------------------------------------

sub _get_form {
  my ($self, $query, $submit_name) = @_;
  my $u = Mojo::URL->new($self->{cfg}{legacy_url})->query(%$query);
  my $tx = $self->{ua}->get($u);
  my $res = $tx->result;
  die "LegacyCGI GET form failed (" . $res->code . ")\n" unless $res->is_success;

  my $dom = Mojo::DOM->new($res->body);
  my $target_form;

  if ($submit_name) {
    for my $f ($dom->find('form')->each) {
      if ($f->find("input[name=\"$submit_name\"], button[name=\"$submit_name\"]")->size) {
        $target_form = $f;
        last;
      }
    }
  }
  $target_form ||= $dom->at('main form') unless $submit_name;
  die "LegacyCGI: expected form with submit '$submit_name' not found\n" unless $target_form;

  my %params;
  for my $inp ($target_form->find('input')->each) {
    my $name = $inp->attr('name');
    next unless defined $name && $name ne '';
    my $type = lc($inp->attr('type') // 'text');
    next if $type eq 'submit' || $type eq 'button' || $type eq 'reset';
    if ($type eq 'checkbox' || $type eq 'radio') {
      next unless defined $inp->attr('checked');
    }
    $params{$name} = $inp->attr('value') // '';
  }
  for my $sel ($target_form->find('select')->each) {
    my $name = $sel->attr('name');
    next unless defined $name && $name ne '';
    my $opt = $sel->at('option[selected]') || $sel->at('option');
    $params{$name} = defined $opt ? ($opt->attr('value') // $opt->text) : '';
  }
  for my $ta ($target_form->find('textarea')->each) {
    my $name = $ta->attr('name');
    next unless defined $name && $name ne '';
    $params{$name} = $ta->text // '';
  }

  return \%params;
}

sub _post_and_classify {
  my ($self, $form, $success_re) = @_;
  my $tx = $self->{ua}->post($self->{cfg}{legacy_url} => form => $form);
  return _classify_response($tx->result, $success_re);
}

sub _classify_response {
  my ($res, $success_re) = @_;
  my $code = $res->code // 0;
  if (!$res->is_success) {
    return {
      supported => 1,
      ok        => 0,
      outcome   => 'infra_error',
      errors    => ["HTTP $code from legacy CGI"],
    };
  }

  my $dom = Mojo::DOM->new($res->body);
  my @errors   = map { _trim($_->all_text) } $dom->find('.s-alert--error')->each;
  my @success  = map { _trim($_->all_text) } $dom->find('.s-alert--success')->each;
  my @warnings = map { _trim($_->all_text) } $dom->find('.s-alert--warning')->each;

  # Catch legacy CGI errors printed outside .s-alert--error (e.g. h2 errors)
  my $body_text = $res->body;
  if (!@errors && $body_text =~ /Cannot change references to point to ACL being deleted/i) {
    push @errors, 'Cannot change references to point to ACL being deleted!';
  }

  my $ok = 0;
  if (@errors) {
    $ok = 0;
  } elsif (defined $success_re) {
    $ok = ($body_text =~ $success_re) ? 1 : 0;
    push @errors, 'Expected success confirmation not present in CGI HTML'
      unless $ok;
  } else {
    $ok = 1;
  }

  return {
    supported => 1,
    ok        => $ok,
    outcome   => ($ok ? 'ok' : 'rejected'),
    http_status => $code,
    response => { errors => \@errors },
    errors    => \@errors,
    messages  => \@success,
    warnings  => \@warnings,
  };
}

sub _lookup_host_id {
  my ($self, $server, $zone, $hostname) = @_;
  return $self->_lookup_scalar(
    q{SELECT h.id
      FROM hosts h
      JOIN zones z ON z.id = h.zone
      JOIN servers s ON s.id = z.server
      WHERE s.name = ? AND z.name = ? AND h.domain = ?},
    $server, $zone, $hostname
  );
}

sub _lookup_scalar {
  my ($self, $sql, @bind) = @_;
  my $dbh = connect_db($self->{cfg}, $self->{cfg}{legacy_db});
  my ($val) = $dbh->selectrow_array($sql, undef, @bind);
  $dbh->disconnect;
  return $val;
}

sub _extract_alerts_text {
  my ($html) = @_;
  my $dom = Mojo::DOM->new($html);
  my @alerts = map { _trim($_->all_text) } $dom->find('.s-alert')->each;
  return join('; ', @alerts) || substr($html, 0, 300);
}

sub _trim {
  my ($s) = @_;
  $s //= '';
  $s =~ s/\s+/ /g;
  $s =~ s/^\s+|\s+$//g;
  return $s;
}

1;
