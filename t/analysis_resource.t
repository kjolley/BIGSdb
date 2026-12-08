#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use File::Temp qw(tempdir);
use CGI;
use Digest::SHA   qw(sha256_hex);
use Log::Log4perl qw(:easy);
use BIGSdb::Plugins::LocusExplorer;
use BIGSdb::Utils;
Log::Log4perl->easy_init($OFF);
{

	package MockResourceLocusExplorer;
	use parent qw(BIGSdb::Plugins::LocusExplorer);

	sub get_set_id {
		my ($self) = @_;
		return $self->{'test_set_id'};
	}
}
my $tmp_dir = tempdir( CLEANUP => 1 );

sub make_plugin {
	return bless {
		instance => 'test_db',
		username => 'test_user',
		config   => {
			secure_tmp_dir => $tmp_dir,
			secure_cookies => 1
		},
		cgi => CGI->new( {} )
	  },
	  'MockResourceLocusExplorer';
}
subtest 'Secure random token' => sub {
	my $token = BIGSdb::Utils::secure_random_hex(32);
	like( $token, qr/\A[0-9a-f]{64}\z/x, 'Correct token format' );
	isnt( BIGSdb::Utils::secure_random_hex(32), $token, 'Independent token generation' );
};
subtest 'Authenticated owner' => sub {
	my $plugin = make_plugin();
	is_deeply(
		$plugin->get_analysis_owner,
		{
			type     => 'user',
			username => 'test_user'
		},
		'Authenticated identity'
	);
};
subtest 'Anonymous owner' => sub {
	my $plugin = make_plugin();
	delete $plugin->{'username'};
	ok( !$plugin->get_analysis_owner, 'No initial anonymous session' );
	$plugin->{'new_analysis_session'} = 'a' x 64;
	is_deeply(
		$plugin->get_analysis_owner,
		{
			type   => 'session',
			digest => sha256_hex( 'a' x 64 )
		},
		'Session token hashed'
	);
	$plugin->{'new_analysis_session'} = 'invalid';
	ok( !$plugin->get_analysis_owner, 'Malformed session rejected' );
};
subtest 'Create anonymous session' => sub {
	my $plugin = make_plugin();
	delete $plugin->{'username'};
	$plugin->create_analysis_session;
	like( $plugin->{'new_analysis_session'}, qr/\A[0-9a-f]{64}\z/x, 'Secure session generated' );
	is( scalar @{ $plugin->{'cookies'} }, 1, 'Session cookie created' );
	my $token = $plugin->{'new_analysis_session'};
	$plugin->create_analysis_session;
	is( $plugin->{'new_analysis_session'}, $token, 'Existing session retained' );
	is( scalar @{ $plugin->{'cookies'} },  1,      'No duplicate cookie' );
};
## no critic (Subroutines::ProtectPrivateSubs)
subtest 'Local resource ownership' => sub {
	my $plugin  = make_plugin();
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' }
	};
	my $records     = [ { id => 'allele-A', sequence => 'ACGT' }, { id => 'allele-B', sequence => 'AGGT' } ];
	my $resource_id = $plugin->_store_local_alignment_resource( $context, $records );
	like( $resource_id, qr/\A[0-9a-f]{64}\z/x, 'Secure resource identifier' );
	my $resource = $plugin->_get_local_alignment_resource( $resource_id, 'test_locus' );
	is_deeply( $resource->{'records'}, $records, 'Sequence records preserved' );
	my $alignment = $plugin->_get_alignment_resource(
		{
			locus       => 'test_locus',
			resource_id => $resource_id
		}
	);
	is( $alignment->{'operation'}, 'align', 'Immediate resource has alignment operation' );
	is_deeply( $alignment->{'records'}, $records, 'Immediate alignment records preserved' );
	ok(
		!$plugin->_get_alignment_resource(
			{
				locus       => 'test_locus',
				resource_id => $resource_id,
				operation   => 'translate'
			}
		),
		'Immediate resource cannot be retrieved as translated protein'
	);
	$plugin->{'username'} = 'other_user';
	ok( !$plugin->_get_local_alignment_resource( $resource_id, 'test_locus' ), 'Cross-user access rejected' );
	$plugin->{'username'} = 'test_user';
	$plugin->{'instance'} = 'other_db';
	ok( !$plugin->_get_local_alignment_resource( $resource_id, 'test_locus' ), 'Cross-database access rejected' );
	$plugin->{'instance'} = 'test_db';
	ok( !$plugin->_get_local_alignment_resource( $resource_id, 'other_locus' ), 'Cross-locus access rejected' );
	$plugin->{'test_set_id'} = 2;
	ok( !$plugin->_get_local_alignment_resource( $resource_id, 'test_locus' ), 'Cross-set access rejected' );
	delete $plugin->{'test_set_id'};
	ok( $plugin->_get_local_alignment_resource( $resource_id, 'test_locus' ),
		'Original owner can still retrieve resource' );
	unlink "$tmp_dir/BIGSdb_$resource_id.analysis";
	ok( !$plugin->_get_local_alignment_resource( $resource_id, 'test_locus' ), 'Expired resource rejected' );
};
subtest 'Anonymous local resource' => sub {
	my $plugin = make_plugin();
	delete $plugin->{'username'};
	$plugin->{'new_analysis_session'} = 'a' x 64;
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' }
	};
	my $records     = [ { id => '1', sequence => 'ACGT' } ];
	my $resource_id = $plugin->_store_local_alignment_resource( $context, $records );
	ok( $plugin->_get_local_alignment_resource( $resource_id, 'test_locus' ), 'Anonymous owner authorised' );
	$plugin->{'new_analysis_session'} = 'b' x 64;
	ok( !$plugin->_get_local_alignment_resource( $resource_id, 'test_locus' ), 'Different anonymous session rejected' );
	delete $plugin->{'new_analysis_session'};
	ok( !$plugin->_get_local_alignment_resource( $resource_id, 'test_locus' ), 'Missing anonymous session rejected' );
};
subtest 'Invalid resource identifiers' => sub {
	my $plugin = make_plugin();
	foreach my $resource_id ( '../test', '/etc/passwd', 'invalid', q() ) {
		ok( !$plugin->_get_local_alignment_resource( $resource_id, 'test_locus' ),
			'Invalid resource identifier rejected' );
	}
};
## use critic
done_testing;
