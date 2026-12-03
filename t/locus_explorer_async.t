#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use CGI;
use Log::Log4perl qw(:easy);
use BIGSdb::Plugins::LocusExplorer;
Log::Log4perl->easy_init($OFF);
{

	package MockAsyncJobManager;

	sub get_job {
		my ( $self, $job_id ) = @_;
		return $self->{'jobs'}->{$job_id};
	}

	sub get_job_params {
		my ( $self, $job_id ) = @_;
		return $self->{'params'}->{$job_id};
	}
}
{

	package MockAsyncDatastore;

	sub get_locus_list {
		return ( ['test_locus'], {} );
	}
}
{

	package MockAsyncLocusExplorer;
	use parent qw(BIGSdb::Plugins::LocusExplorer);

	sub get_guid {
		my ($self) = @_;
		return $self->{'guid'};
	}

	sub get_set_id {
		return;
	}
}

sub make_plugin {
	my $job_id  = 'BIGSdb_12345';
	my $manager = bless {
		jobs => {
			$job_id => {
				id           => $job_id,
				module       => 'SequenceAlignment',
				dbase_config => 'test_db',
				username     => 'test_user',
				status       => 'finished'
			}
		},
		params => {
			$job_id => {
				locus        => 'test_locus',
				owner_guid   => 'test_guid',
				input_digest => 'test_digest'
			}
		}
	  },
	  'MockAsyncJobManager';
	return bless {
		instance   => 'test_db',
		username   => 'test_user',
		guid       => 'test_guid',
		jobManager => $manager,
		datastore  => bless( {}, 'MockAsyncDatastore' ),
		cgi        => CGI->new( {} )
	  },
	  'MockAsyncLocusExplorer';
}
## no critic (Subroutines::ProtectPrivateSubs)
subtest 'Authorised alignment task' => sub {
	my $plugin = make_plugin();
	my $task   = $plugin->_get_authorised_alignment_job('BIGSdb_12345');
	ok( $task, 'Authorised task retrieved' );
	is( $task->{'job'}->{'status'}, 'finished', 'Correct status' );
};
subtest 'Invalid job identifier' => sub {
	my $plugin = make_plugin();
	ok( !$plugin->_get_authorised_alignment_job('../invalid'), 'Invalid identifier rejected' );
};
subtest 'Cross-database access' => sub {
	my $plugin = make_plugin();
	$plugin->{'instance'} = 'other_db';
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Cross-database access rejected' );
};
subtest 'Cross-user access' => sub {
	my $plugin = make_plugin();
	$plugin->{'username'} = 'other_user';
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Cross-user access rejected' );
};
subtest 'Different browser GUID' => sub {
	my $plugin = make_plugin();
	$plugin->{'guid'} = 'other_guid';
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Different GUID rejected' );
};
subtest 'Inaccessible locus' => sub {
	my $plugin = make_plugin();
	$plugin->{'jobManager'}->{'params'}->{'BIGSdb_12345'}->{'locus'} =
	  'other_locus';
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Inaccessible locus rejected' );
};
subtest 'Wrong job module' => sub {
	my $plugin = make_plugin();
	$plugin->{'jobManager'}->{'jobs'}->{'BIGSdb_12345'}->{'module'} =
	  'GenomeComparator';
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Unrelated job rejected' );
};
subtest 'Expired task' => sub {
	my $plugin = make_plugin();
	delete $plugin->{'jobManager'}->{'jobs'}->{'BIGSdb_12345'};
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Expired task rejected' );
};
subtest 'Alignment input digest' => sub {
	my $plugin  = make_plugin();
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' }
	};
	my $records = [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'AGT' } ];
	my $digest  = $plugin->_get_alignment_digest( $context, $records );
	like( $digest, qr/\A[0-9a-f]{64}\z/x, 'SHA-256 digest' );
	is( $plugin->_get_alignment_digest( $context, $records ), $digest, 'Deterministic digest' );
	$records->[1]->{'sequence'} = 'ACT';
	isnt( $plugin->_get_alignment_digest( $context, $records ), $digest, 'Sequence modification changes digest' );
};
## use critic
done_testing;
