package SauronBehavioral::RestAPI;
use strict;
use warnings;

use Mojo::UserAgent;
use Mojo::URL;
use JSON::PP ();

sub new {
  my ($class, %args) = @_;
  my $cfg = $args{cfg} or die "cfg required\n";
  my $ua = Mojo::UserAgent->new;
  $ua->max_redirects(0);
  $ua->request_timeout(30);

  return bless {
    cfg       => $cfg,
    ua        => $ua,
    logged_in => 0,
  }, $class;
}

sub login {
  my ($self) = @_;
  my $cfg = $self->{cfg};
  my $tx = $self->{ua}->post(
    "$cfg->{api_url}/auth/login" => json => {
      email    => $cfg->{admin_email},
      password => $cfg->{admin_pass},
    }
  );
  my $res = $tx->result;
  die "RestAPI login failed (" . ($res->code // 0) . "): " . $res->body . "\n"
    unless $res->code == 200 && ref($res->json) eq 'HASH' && $res->headers->set_cookie;

  $self->{logged_in} = 1;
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
      reason    => "RestAPI adapter does not implement '$op'",
    };
  }

  return $handler->($self, $params);
}

sub _op_host_create {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $zone   = $p->{zone}   || $self->{cfg}{default_zone};

  my %body = (
    hostname => $p->{hostname},
    type     => $p->{type} // 'host',
  );
  for my $k (qw(ttl comment info ether grp cname_txt net)) {
    $body{$k} = $p->{$k} if exists $p->{$k};
  }
  if ($p->{ips}) {
    $body{ips} = [ map { +{
      ip      => $_->{ip},
      reverse => (($_->{reverse} // 1) ? JSON::PP::true : JSON::PP::false),
      forward => (($_->{forward} // 1) ? JSON::PP::true : JSON::PP::false),
    } } @{$p->{ips}} ];
  }
  if ($p->{txt_l}) {
    $body{txt_l} = [ map { +{
      txt     => $_->{txt},
      comment => $_->{comment} // '',
    } } @{$p->{txt_l}} ];
  }

  my $tx = $self->{ua}->post(
    "$self->{cfg}{api_url}/servers/$server/zones/$zone/hosts" => json => \%body
  );
  return _classify_tx($tx);
}

sub _op_host_update {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $zone   = $p->{zone}   || $self->{cfg}{default_zone};
  my $host   = $p->{hostname};

  my %body;
  for my $k (qw(ttl comment info ether grp type)) {
    $body{$k} = $p->{$k} if exists $p->{$k};
  }
  if ($p->{ips}) {
    $body{ips} = [ map { +{
      ip      => $_->{ip},
      reverse => (($_->{reverse} // 1) ? JSON::PP::true : JSON::PP::false),
      forward => (($_->{forward} // 1) ? JSON::PP::true : JSON::PP::false),
    } } @{$p->{ips}} ];
  }

  my $tx = $self->{ua}->put(
    "$self->{cfg}{api_url}/servers/$server/zones/$zone/hosts/$host" => json => \%body
  );
  return _classify_tx($tx);
}

sub _op_host_delete {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $zone   = $p->{zone}   || $self->{cfg}{default_zone};
  my $host   = $p->{hostname};

  my $tx = $self->{ua}->delete(
    "$self->{cfg}{api_url}/servers/$server/zones/$zone/hosts/$host"
  );
  return _classify_tx($tx);
}

sub _op_host_disable {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $zone   = $p->{zone}   || $self->{cfg}{default_zone};
  my $host   = $p->{hostname};

  my $tx = $self->{ua}->put(
    "$self->{cfg}{api_url}/servers/$server/zones/$zone/hosts/$host" => json => {
      type => 'reservation',
    }
  );
  return _classify_tx($tx);
}

sub _op_zone_create {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};

  my %body = (
    name => $p->{name},
    type => $p->{type} // 'M',
  );
  $body{reverse} = ($p->{reverse} ? JSON::PP::true : JSON::PP::false)
    if exists $p->{reverse};
  $body{comment} = $p->{comment} if exists $p->{comment};
  $body{ttl}     = $p->{ttl}     if exists $p->{ttl};

  my $tx = $self->{ua}->post(
    "$self->{cfg}{api_url}/servers/$server/zones" => json => \%body
  );
  return _classify_tx($tx);
}

sub _op_zone_update {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $zone   = $p->{zone}   || $self->{cfg}{default_zone};

  my %body;
  $body{ttl}     = $p->{ttl}     if exists $p->{ttl};
  $body{comment} = $p->{comment} if exists $p->{comment};

  my $tx = $self->{ua}->put(
    "$self->{cfg}{api_url}/servers/$server/zones/$zone" => json => \%body
  );
  return _classify_tx($tx);
}

sub _op_net_create {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};

  my %body = (
    netname => $p->{netname},
    net     => $p->{net},
  );
  $body{name}    = $p->{name}    if exists $p->{name};
  $body{comment} = $p->{comment} if exists $p->{comment};
  $body{subnet}  = ($p->{subnet} ? JSON::PP::true : JSON::PP::false) if exists $p->{subnet};
  $body{dummy}   = ($p->{dummy}  ? JSON::PP::true : JSON::PP::false) if exists $p->{dummy};

  my $tx = $self->{ua}->post(
    "$self->{cfg}{api_url}/servers/$server/networks" => json => \%body
  );
  return _classify_tx($tx);
}

sub _op_acl_create {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};

  my %body = (
    name => $p->{name},
  );
  $body{comment} = $p->{comment} if exists $p->{comment};
  if ($p->{acl}) {
    $body{acl} = [ map { +{
      mode    => $_->{mode} // 0,
      ip      => $_->{ip},
      acl     => $_->{acl}  // -1,
      tkey    => $_->{tkey} // -1,
      op      => $_->{op}   // 0,
      comment => $_->{comment} // '',
    } } @{$p->{acl}} ];
  }

  my $tx = $self->{ua}->post(
    "$self->{cfg}{api_url}/servers/$server/acls" => json => \%body
  );
  return _classify_tx($tx);
}

sub _op_acl_delete {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $u = Mojo::URL->new("$self->{cfg}{api_url}/servers/$server/acls/$p->{name}");
  if (defined $p->{reassign_to} && $p->{reassign_to} > 0) {
    $u->query(reassign_to => $p->{reassign_to});
  }
  my $tx = $self->{ua}->delete($u);
  return _classify_tx($tx);
}

sub _op_vlan_delete {
  my ($self, $p) = @_;
  my $server = $p->{server} || $self->{cfg}{default_server};
  my $tx = $self->{ua}->delete(
    "$self->{cfg}{api_url}/servers/$server/vlans/$p->{name}"
  );
  return _classify_tx($tx);
}

sub _classify_tx {
  my ($tx) = @_;
  my $res  = $tx->result;
  my $code = $res->code // 0;
  my $json = eval { $res->json };

  if ($code >= 200 && $code < 300) {
    die "HTTP $code without expected JSON object\n" unless $code == 204 || ref($json) eq 'HASH';
    my %values = map { $_ => $json->{$_} } grep { exists $json->{$_} }
      qw(id hostname domain type name net netname ttl);
    return {
      response => \%values,
      supported   => 1,
      ok          => 1,
      outcome     => 'ok',
      http_status => $code,
      errors      => [],
      messages    => ["HTTP $code"],
    };
  }

  if ($code >= 400 && $code < 500) {
    my @errs;
    if (ref $json eq 'HASH') {
      if ($json->{message}) {
        push @errs, $json->{message};
      } elsif (ref $json->{errors} eq 'ARRAY') {
        for my $e (@{$json->{errors}}) {
          push @errs, ($e->{path} ? "$e->{path}: " : '') . ($e->{message} // 'invalid');
        }
      } elsif ($json->{error}) {
        push @errs, $json->{error};
      }
    }
    @errs = ("HTTP $code") unless @errs;
    return {
      supported   => 1,
      ok          => 0,
      outcome     => 'rejected',
      response    => { error => $json->{error}, errors => \@errs },
      http_status => $code,
      errors      => \@errs,
      messages    => [],
    };
  }

  return {
    supported   => 1,
    ok          => 0,
    outcome     => 'infra_error',
    http_status => $code,
    errors      => ["HTTP $code: " . substr($res->body // '', 0, 300)],
    messages    => [],
  };
}

1;
