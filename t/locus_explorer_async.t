## no critic
#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use CGI;
use Log::Log4perl qw(:easy);
use Digest::SHA   qw(sha256_hex);
use JSON          qw(decode_json);
use File::Temp    qw(tempdir);
use BIGSdb::Plugins::LocusExplorer;
use BIGSdb::SequenceAnalysis qw(get_site_stats);
Log::Log4perl->easy_init($OFF);
{

	package MockAsyncJobManager;    ## no critic (Modules::ProhibitMultiplePackages)

	sub get_job {
		my ( $self, $job_id ) = @_;
		return $self->{'jobs'}->{$job_id};
	}

	sub get_job_params {
		my ( $self, $job_id ) = @_;
		return $self->{'params'}->{$job_id};
	}

	sub find_reusable_jobs {
		my ($self) = @_;
		return $self->{'reusable_jobs'} // [];
	}

	sub job_data_exists {
		my ( $self, $job_id, $key ) = @_;
		return exists $self->{'data'}->{$job_id}->{$key};
	}

	sub get_job_data {
		my ( $self, $job_id, $key ) = @_;
		return $self->{'data'}->{$job_id}->{$key};
	}

	sub add_job {
		my ( $self, $submission ) = @_;
		$self->{'submission'} = $submission;
		$self->{'add_job_calls'}++;
		my $job_id = 'BIGSdb_67890';
		$self->{'jobs'}->{$job_id} = {
			id           => $job_id,
			module       => $submission->{'module'},
			dbase_config => $submission->{'dbase_config'},
			username     => $submission->{'username'},
			status       => 'submitted'
		};
		$self->{'params'}->{$job_id} = $submission->{'parameters'};
		$self->{'data'}->{$job_id}   = $submission->{'data'};
		return $job_id;
	}

	sub get_jobs_ahead_in_queue {
		return 0;
	}
}
{

	package MockAsyncDatastore;    ## no critic (Modules::ProhibitMultiplePackages)

	sub get_locus_list {
		return ( ['test_locus'], {} );
	}

	sub get_locus_info {
		my ($self) = @_;
		return {
			allele_id_format => $self->{'allele_id_format'} // 'integer',
			data_type        => 'DNA'
		};
	}

	sub run_query {
		my ( $self, $qry, $values ) = @_;
		if ( $qry =~ /new_version\ IS\ NULL/x ) {
			$self->{'current_isolate_queries'}++;
			return $self->{'current_isolates'} // [];
		}
		if ( $qry =~ /\ASELECT\ COUNT\(DISTINCT\ id\)\ FROM\ isolates\ WHERE\ id\ IN\ \(\?/x ) {
			$self->{'visibility_count_queries'}++;
			my %available = map { $_ => 1 } @{ $self->{'isolates'} // [] };
			return scalar grep { $available{$_} } @$values;
		}
		if ( $qry =~ /\ASELECT\ COUNT\(DISTINCT\ id\)\ FROM\ isolates\z/x ) {
			$self->{'isolate_count_queries'}++;
			return scalar @{ $self->{'isolates'} // [] };
		}
		if ( $qry =~ /\ASELECT\ DISTINCT\ id\ FROM\ isolates\ WHERE\ id\ IN\ \(\?/x ) {
			$self->{'visibility_queries'}++;
			$self->{'visibility_params'} = [@$values];
			my %available = map { $_ => 1 } @{ $self->{'isolates'} // [] };
			return [ grep { $available{$_} } @$values ];
		}
		die "Unexpected query: $qry";
	}
}
{

	package MockAsyncLocusExplorer;    ## no critic (Modules::ProhibitMultiplePackages)
	use parent qw(BIGSdb::Plugins::LocusExplorer);

	sub get_analysis_owner {
		my ($self) = @_;
		return $self->{'analysis_owner'};
	}

	sub get_set_id {
		return;
	}

	sub _print_variation_results {     ## no critic (Subroutines::ProhibitUnusedPrivateSubroutines)
		my ( $self, $locus, $records, $options ) = @_;
		$self->{'rendered_job'} = $options->{'job_id'};
		return;
	}

	sub _print_alignment_wait {        ## no critic (Subroutines::ProhibitUnusedPrivateSubroutines)
		my ( $self, $job_id, $count, $options ) = @_;
		$self->{'waiting_job'}     = $job_id;
		$self->{'waiting_count'}   = $count;
		$self->{'waiting_options'} = $options;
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
				owner_type   => 'user',
				input_digest => 'test_digest'
			}
		}
	  },
	  'MockAsyncJobManager';
	return bless {
		instance       => 'test_db',
		username       => 'test_user',
		analysis_owner => {
			type     => 'user',
			username => 'test_user'
		},
		jobManager => $manager,
		datastore  => bless( {}, 'MockAsyncDatastore' ),
		cgi        => CGI->new( {} )
	  },
	  'MockAsyncLocusExplorer';
}

sub make_reusable_plugin {
	my ($status) = @_;
	my $plugin   = make_plugin();
	my $job_id   = 'BIGSdb_12345';
	my $manager  = $plugin->{'jobManager'};
	$manager->{'reusable_jobs'}               = [$job_id];
	$manager->{'jobs'}->{$job_id}->{'status'} = $status;
	$manager->{'data'}->{$job_id}             = {
		alignment  => [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'A-GT' } ],
		site_stats => [ { position => 1 }, { position => 2 }, { position => 3 }, { position => 4 } ]
	};
	return $plugin;
}

sub make_inspection_plugin {
	my ($operation) = @_;
	my $plugin      = make_reusable_plugin('finished');
	my $job_id      = 'BIGSdb_12345';
	my $manager     = $plugin->{'jobManager'};
	my $params      = $manager->{'params'}->{$job_id};
	$params->{'data_type'} = 'DNA';
	$params->{'operation'} = $operation;
	if ( $operation eq 'translate' ) {
		$manager->{'data'}->{$job_id}->{'alignment'} = [
			{
				id         => 'protein_1',
				sequence   => 'MKA',
				weight     => 3,
				allele_ids => [ '1', '10', '2' ]
			},
			{
				id         => 'protein_2',
				sequence   => 'MKV',
				weight     => 1,
				allele_ids => ['3']
			}
		];
	} else {
		$manager->{'data'}->{$job_id}->{'alignment'} =
		  [ { id => '10', sequence => 'ACGT' }, { id => '2', sequence => 'A-GT' }, { id => '1', sequence => 'AGGT' } ];
	}
	$plugin->{'cgi'} = CGI->new(
		{
			locus     => 'test_locus',
			job_id    => $job_id,
			operation => $operation
		}
	);
	return $plugin;
}
subtest 'Reuse completed alignment' => sub {
	my $plugin     = make_reusable_plugin('finished');
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( $plugin->_reuse_alignment( $submission, 2 ), 'Completed alignment reused' );
	is( $plugin->{'rendered_job'}, 'BIGSdb_12345', 'Existing results rendered' );
	ok( !defined $plugin->{'waiting_job'}, 'No waiting interface required' );
};
subtest 'Reuse running alignment' => sub {
	my $plugin     = make_reusable_plugin('started');
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( $plugin->_reuse_alignment( $submission, 2 ), 'Running alignment reused' );
	is( $plugin->{'waiting_job'}, 'BIGSdb_12345', 'Existing job monitored' );
	ok( !defined $plugin->{'rendered_job'}, 'No premature result rendering' );
};
subtest 'Reuse queued alignment' => sub {
	my $plugin     = make_reusable_plugin('submitted');
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( $plugin->_reuse_alignment( $submission, 2 ), 'Queued alignment reused' );
	is( $plugin->{'waiting_job'}, 'BIGSdb_12345', 'Existing queued job monitored' );
};
subtest 'Do not reuse incomplete alignment' => sub {
	my $plugin = make_reusable_plugin('finished');
	delete $plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'site_stats'};
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( !$plugin->_reuse_alignment( $submission, 2 ), 'Incomplete alignment rejected' );
	ok( !defined $plugin->{'rendered_job'},           'Incomplete results not rendered' );
};
subtest 'Do not reuse different sequence snapshot' => sub {
	my $plugin     = make_reusable_plugin('finished');
	my $submission = { parameters => { input_digest => 'different_digest' } };
	ok( !$plugin->_reuse_alignment( $submission, 2 ), 'Different input digest rejected' );
};
subtest 'Do not reuse unauthorised alignment' => sub {
	my $plugin = make_reusable_plugin('finished');
	$plugin->{'analysis_owner'} = {
		type     => 'user',
		username => 'other_user'
	};
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( !$plugin->_reuse_alignment( $submission, 2 ), 'Unauthorised alignment rejected' );
};
subtest 'Do not reuse failed alignment' => sub {
	my $plugin     = make_reusable_plugin('failed');
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( !$plugin->_reuse_alignment( $submission, 2 ), 'Failed alignment rejected' );
};
subtest 'No reusable alignment' => sub {
	my $plugin     = make_plugin();
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( !$plugin->_reuse_alignment( $submission, 2 ), 'No reusable job found' );
};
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
subtest 'Different analysis owner' => sub {
	my $plugin = make_plugin();
	$plugin->{'analysis_owner'} = {
		type     => 'user',
		username => 'other_user'
	};
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Different analysis owner rejected' );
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
subtest 'Anonymous alignment ownership' => sub {
	my $plugin  = make_plugin();
	my $job_id  = 'BIGSdb_12345';
	my $manager = $plugin->{'jobManager'};
	delete $plugin->{'username'};
	delete $manager->{'jobs'}->{$job_id}->{'username'};
	$manager->{'params'}->{$job_id}->{'owner_type'}   = 'session';
	$manager->{'params'}->{$job_id}->{'owner_digest'} = 'a' x 64;
	$plugin->{'analysis_owner'}                       = {
		type   => 'session',
		digest => 'a' x 64
	};
	ok( $plugin->_get_authorised_alignment_job($job_id), 'Matching anonymous session authorised' );
	$plugin->{'analysis_owner'}->{'digest'} = 'b' x 64;
	ok( !$plugin->_get_authorised_alignment_job($job_id), 'Different anonymous session rejected' );
	delete $plugin->{'analysis_owner'};
	ok( !$plugin->_get_authorised_alignment_job($job_id), 'Missing session rejected' );
};
subtest 'Legacy alignment ownership' => sub {
	my $plugin = make_plugin();
	delete $plugin->{'jobManager'}->{'params'}->{'BIGSdb_12345'}->{'owner_type'};
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Legacy ownership metadata rejected' );
};
subtest 'Protein analysis fingerprint' => sub {
	my $plugin  = make_plugin();
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' }
	};
	my $records    = [ { id => '1', sequence => 'ATGAAA' }, { id => '2', sequence => 'ATGAAG' } ];
	my $dna_digest = $plugin->_get_alignment_digest( $context, $records );
	my $options    = {
		operation         => 'translate',
		orf               => 1,
		translation_table => 11
	};
	my $protein_digest = $plugin->_get_alignment_digest( $context, $records, $options );
	isnt( $protein_digest, $dna_digest, 'Protein and nucleotide fingerprints differ' );
	is( $plugin->_get_alignment_digest( $context, $records, $options ),
		$protein_digest, 'Protein fingerprint deterministic' );
	$options->{'translation_table'} = 4;
	isnt( $plugin->_get_alignment_digest( $context, $records, $options ),
		$protein_digest, 'Genetic code changes fingerprint' );
	$options->{'translation_table'} = 11;
	$options->{'orf'}               = 2;
	isnt( $plugin->_get_alignment_digest( $context, $records, $options ),
		$protein_digest, 'Reading frame changes fingerprint' );
};
subtest 'Nucleotide fingerprint compatibility' => sub {
	my $plugin  = make_plugin();
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' }
	};
	my $records = [ { id => '1', sequence => 'ACGT' } ];
	is(
		$plugin->_get_alignment_digest( $context, $records ),
		$plugin->_get_alignment_digest( $context, $records, { operation => 'align' } ),
		'Explicit alignment operation does not change nucleotide digest'
	);
};
subtest 'Reconstruct translated allele records' => sub {
	my $plugin = make_plugin();
	my $groups = [
		{
			id         => 'protein_1',
			sequence   => 'MKA',
			weight     => 2,
			allele_ids => [ '1', '3' ]
		},
		{
			id         => 'protein_2',
			sequence   => 'MKV',
			weight     => 1,
			allele_ids => ['2']
		},
		{
			id         => 'protein_3',
			sequence   => q(),
			weight     => 1,
			allele_ids => ['4']
		}
	];
	is_deeply(
		$plugin->_get_translated_allele_records($groups),
		[
			{ id => '1', sequence => 'MKA' },
			{ id => '3', sequence => 'MKA' },
			{ id => '2', sequence => 'MKV' },
			{ id => '4', sequence => q() }
		],
		'All allele translations reconstructed'
	);
};
subtest 'Variation landscape data' => sub {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	my $sites = [
		{
			position       => 1,
			counts         => { A => 3, G => 1 },
			sequence_count => 4,
			valid_count    => 4,
			consensus      => 'A',
			conservation   => 0.75,
			coverage       => 1,
			diversity      => 0.5,
			entropy        => 0.811278
		}
	];
	my $data = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type => 'DNA',
			job_id    => 'BIGSdb_12345'
		}
	);
	is( $data->{'data_type'},         'DNA', 'Correct data type' );
	is( scalar @{ $data->{'sites'} }, 1,     'One position' );
	is_deeply( $data->{'sites'}->[0]->{'counts'}, { A => 3, G => 1 }, 'Residue counts preserved' );
	is( $data->{'resource'}->{'job_id'},   'BIGSdb_12345', 'Queued resource identifier preserved' );
	is( $data->{'resource'}->{'function'}, 'siteExplorer', 'Correct Site Explorer endpoint' );
	ok( !defined $data->{'resource'}->{'resource_id'}, 'No unrelated local resource identifier' );
};
subtest 'Local variation landscape resource' => sub {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	my $data = $plugin->_get_variation_landscape_data(
		'test_locus',
		[],
		{
			data_type   => 'DNA',
			resource_id => 'a' x 64
		}
	);
	is( $data->{'resource'}->{'resource_id'}, 'a' x 64, 'Local resource identifier preserved' );
	ok( !defined $data->{'resource'}->{'job_id'}, 'No queued job identifier' );
};
subtest 'Safe variation JSON embedding' => sub {
	my $plugin = make_plugin();
	my $data   = { label => '</script><script>alert(1)</script>&' };
	my $json   = $plugin->_get_variation_json($data);
	unlike( $json, qr/</x, 'No literal opening angle bracket' );
	unlike( $json, qr/>/x, 'No literal closing angle bracket' );
	unlike( $json, qr/&/x, 'No literal ampersand' );
	is_deeply( JSON::decode_json($json), $data, 'Original JSON data preserved' );
};
subtest 'Variation statistics download rows' => sub {
	my $plugin = make_plugin();
	my $sites  = [
		{
			position       => 1,
			consensus      => 'A',
			sequence_count => 4,
			valid_count    => 4,
			coverage       => 1,
			conservation   => 0.75,
			entropy        => 0.811278,
			diversity      => 0.5
		},
		{
			position        => 2,
			sequence_count  => 4,
			valid_count     => 0,
			coverage        => 0,
			ambiguous_count => 4
		}
	];
	my $rows = $plugin->_get_variation_statistics_rows($sites);
	is( scalar @$rows,          3,    'Header and both alignment positions' );
	is( scalar @{ $rows->[0] }, 14,   'Fourteen statistics columns' );
	is( $rows->[1]->[0],        1,    'First alignment position' );
	is( $rows->[1]->[8],        0.75, 'Conservation preserved' );
	ok( !defined $rows->[2]->[9], 'Undefined entropy preserved' );
};
subtest 'Variation residue count download rows' => sub {
	my $plugin = make_plugin();
	my $sites  = [
		{
			position => 1,
			counts   => { A => 3, G => 1 }
		},
		{
			position => 2,
			counts   => { A => 2, N => 1, '-' => 1 }
		}
	];
	is_deeply(
		$plugin->_get_variation_residue_rows($sites),
		[ [ 'Alignment position', '-', 'A', 'G', 'N' ], [ 1, 0, 3, 1, 0 ], [ 2, 1, 2, 0, 1 ] ],
		'All observed residues represented with zero-filled counts'
	);
};
subtest 'Variation FASTA downloads' => sub {
	my $plugin = make_plugin();
	my $records =
	  [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'GTGT' }, { id => '3', sequence => 'ACGT' } ];
	my $sites = get_site_stats($records);
	my $files = $plugin->_get_variation_fasta_files( 'test', $records, $sites, 'DNA' );
	is( scalar @$files, 3, 'Three nucleotide FASTA downloads' );
	is_deeply( $files->[0]->{'records'}, $records, 'Complete alignment preserved' );
	is( $files->[1]->{'records'}->[0]->{'sequence'}, 'ACGT', 'Majority consensus' );
	is( $files->[2]->{'records'}->[0]->{'sequence'}, 'RYGT', 'IUPAC consensus' );
};
subtest 'Peptide FASTA downloads' => sub {
	my $plugin  = make_plugin();
	my $records = [ { id => '1', sequence => 'MKA' }, { id => '2', sequence => 'MKV' } ];
	my $sites   = get_site_stats( $records, { data_type => 'peptide' } );
	my $files   = $plugin->_get_variation_fasta_files( 'test', $records, $sites, 'peptide' );
	is( scalar @$files,                              2,     'No IUPAC download for peptides' );
	is( $files->[1]->{'records'}->[0]->{'sequence'}, 'MKA', 'Deterministic peptide consensus' );
};
subtest 'Weighted protein landscape data' => sub {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	my $records = [ { sequence => 'MKA', weight => 9 }, { sequence => 'MKV', weight => 1 } ];
	foreach my $weighting (qw(allele_definitions distinct_proteins)) {
		my $weighted_records =
		  $weighting eq 'distinct_proteins'
		  ? [ map { +{ %$_, weight => 1 } } @$records ]
		  : $records;
		my $sites = get_site_stats( $weighted_records, { data_type => 'peptide' } );
		my $data  = $plugin->_get_variation_landscape_data(
			'test_locus',
			$sites,
			{
				data_type   => 'peptide',
				job_id      => 'BIGSdb_12345',
				operation   => 'translate',
				translation => 1,
				weighting   => $weighting
			}
		);
		is( $data->{'data_type'}, 'peptide',  'Peptide landscape' );
		is( $data->{'weighting'}, $weighting, 'Selected analytical weighting retained' );
		is(
			$data->{'sites'}->[2]->{'sequence_count'},
			$weighting eq 'distinct_proteins' ? 2 : 10,
			"Correct sequence count for $weighting"
		);
		is(
			$data->{'sites'}->[2]->{'conservation'},
			$weighting eq 'distinct_proteins' ? 0.5 : 0.9,
			"Correct conservation for $weighting"
		);
		ok( !exists $data->{'unique_sites'}, 'No redundant site statistics dataset' );
		ok( !exists $data->{'summaries'},    'No redundant client-side summaries' );
		is( $data->{'resource'}->{'operation'}, 'translate',    'Protein inspection operation preserved' );
		is( $data->{'resource'}->{'job_id'},    'BIGSdb_12345', 'Protein inspection resource preserved' );
	}
};
subtest 'Single dataset landscape compatibility' => sub {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	$plugin->{'system'}->{'dbtype'}      = 'sequences';
	my $sites = get_site_stats( [ { sequence => 'ACGT' }, { sequence => 'AGGT' } ] );
	my $data  = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type => 'DNA',
			job_id    => 'BIGSdb_12345'
		}
	);
	ok( !exists $data->{'unique_sites'}, 'No additional weighting dataset' );
	ok( !exists $data->{'summaries'},    'No weighted summary' );
	is( $data->{'resource'}->{'job_id'}, 'BIGSdb_12345', 'Site Explorer resource preserved' );
	is( $data->{'dbtype'},               'sequences',    'Database type available for nomenclature links' );
};
subtest 'Weighted protein variation downloads' => sub {
	my $plugin = make_plugin();
	my $records =
	  [ { sequence => 'MKA', weight => 10 }, { sequence => 'MKV', weight => 1 }, { sequence => 'MAV', weight => 1 } ];
	my $unique_records = [ map { +{ %$_, weight => 1 } } @$records ];
	my $resources      = {
		site_stats        => get_site_stats( $records,        { data_type => 'peptide' } ),
		unique_site_stats => get_site_stats( $unique_records, { data_type => 'peptide' } )
	};
	my ( @fasta_files, @text_files );
	$plugin->_add_protein_variation_files( 'test', $resources, \@fasta_files, \@text_files );
	is( scalar @fasta_files,                             2,                 'Two consensus downloads' );
	is( scalar @text_files,                              4,                 'Four statistics downloads' );
	is( $fasta_files[0]->{'records'}->[0]->{'sequence'}, 'MKA',             'Allele-weighted consensus' );
	is( $fasta_files[1]->{'records'}->[0]->{'sequence'}, 'MKV',             'Unique-protein-weighted consensus' );
	is( $text_files[0]->{'filename'}, 'test_allele_weighted_positions.txt', 'Allele weighting identified in filename' );
	is(
		$text_files[2]->{'filename'},
		'test_protein_weighted_positions.txt',
		'Protein weighting identified in filename'
	);
};
subtest 'Empty protein variation downloads' => sub {
	my $plugin = make_plugin();
	my ( @fasta_files, @text_files );
	$plugin->_add_protein_variation_files(
		'test',
		{
			site_stats        => [],
			unique_site_stats => []
		},
		\@fasta_files,
		\@text_files
	);
	is_deeply( \@fasta_files, [], 'No empty consensus files' );
	is_deeply( \@text_files,  [], 'No empty statistics files' );
};
subtest 'Inspection alignment resource' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	ok( $resource, 'Authorised resource retrieved' );
	is( $resource->{'operation'},           'align', 'Correct operation' );
	is( $resource->{'data_type'},           'DNA',   'Correct alignment type' );
	is( scalar @{ $resource->{'records'} }, 3,       'Three records' );
};
subtest 'Inspection protein resource' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	ok( $resource, 'Authorised protein resource retrieved' );
	is( $resource->{'operation'}, 'translate', 'Translation operation' );
	is( $resource->{'data_type'}, 'peptide',   'Protein alignment type' );
	ok( !$plugin->_get_site_explorer_records('test_locus'), 'Legacy Site Explorer rejects translated alignment' );
	$plugin->{'cgi'}->param( operation => 'align' );
	ok( !$plugin->_get_inspection_resource, 'Incorrect expected operation rejected' );
};
subtest 'Inspection resource authorisation' => sub {
	my $plugin = make_inspection_plugin('align');
	$plugin->{'analysis_owner'}->{'username'} = 'other_user';
	ok( !$plugin->_get_inspection_resource, 'Different owner rejected' );
	$plugin->{'analysis_owner'}->{'username'} = 'test_user';
	$plugin->{'cgi'}->param( locus => 'other_locus' );
	ok( !$plugin->_get_inspection_resource, 'Inaccessible locus rejected' );
	$plugin->{'cgi'}->param( locus       => 'test_locus' );
	$plugin->{'cgi'}->param( resource_id => 'a' x 64 );
	ok( !$plugin->_get_inspection_resource, 'Ambiguous resource identifiers rejected' );
};
subtest 'Allele site membership' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( pos     => 1 );
	$q->param( residue => 'A' );
	my $result = $plugin->_get_site_members($resource);
	is( $result->{'status'}, 'ok', 'Successful inspection' );
	is( $result->{'total'},  3,    'Three matching alleles' );
	is_deeply( $result->{'allele_ids'}, [ '1', '2', '10' ], 'Alleles sorted numerically' );
	$q->param( offset => 1 );
	$q->param( limit  => 1 );
	$result = $plugin->_get_site_members($resource);
	is_deeply( $result->{'allele_ids'}, ['2'], 'Requested page returned' );
	is( $result->{'total'}, 3, 'Total independent of pagination' );
	$q->param( offset => 10 );
	$result = $plugin->_get_site_members($resource);
	is_deeply( $result->{'allele_ids'}, [], 'Offset beyond end returns empty page' );
};
subtest 'Gap site membership' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	$plugin->{'cgi'}->param( pos     => 2 );
	$plugin->{'cgi'}->param( residue => '-' );
	my $result = $plugin->_get_site_members($resource);
	is( $result->{'total'}, 1, 'One matching gap' );
	is_deeply( $result->{'allele_ids'}, ['2'], 'Correct allele containing gap' );
};
subtest 'Non-integer site membership identifiers' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	$plugin->{'datastore'}->{'allele_id_format'} = 'text';
	$resource->{'records'} = [ { id => 'allele-B', sequence => 'ACGT' }, { id => 'allele-A', sequence => 'ACGT' } ];
	$plugin->{'cgi'}->param( pos     => 1 );
	$plugin->{'cgi'}->param( residue => 'A' );
	my $result = $plugin->_get_site_members($resource);
	is_deeply( $result->{'allele_ids'}, [ 'allele-A', 'allele-B' ], 'Non-integer identifiers preserved and sorted' );
};
subtest 'Protein site membership' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	$plugin->{'cgi'}->param( pos     => 1 );
	$plugin->{'cgi'}->param( residue => 'M' );
	my $result = $plugin->_get_site_members($resource);
	is( $result->{'protein_count'}, 2, 'Two distinct proteins' );
	is( $result->{'allele_count'},  4, 'Four nucleotide alleles' );
	is( $result->{'total'},         2, 'Pagination based on proteins' );
	is_deeply(
		$result->{'groups'},
		[ { id => 'protein_1', allele_count => 3 }, { id => 'protein_2', allele_count => 1 } ],
		'Correct group membership counts'
	);
	$plugin->{'cgi'}->param( pos     => 3 );
	$plugin->{'cgi'}->param( residue => 'V' );
	$result = $plugin->_get_site_members($resource);
	is( $result->{'protein_count'}, 1, 'One matching protein' );
	is( $result->{'allele_count'},  1, 'One matching allele' );
};
subtest 'Protein group allele membership' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	$plugin->{'cgi'}->param( group_id => 'protein_1' );
	my $result = $plugin->_get_protein_members($resource);
	is( $result->{'total'}, 3, 'Three constituent alleles' );
	is_deeply( $result->{'allele_ids'}, [ '1', '2', '10' ], 'Constituent allele identifiers sorted' );
	$plugin->{'cgi'}->param( group_id => 'protein_999' );
	ok( !$plugin->_get_protein_members($resource), 'Unknown protein group rejected' );
};
subtest 'Invalid site inspection parameters' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( residue => 'A' );
	foreach my $pos ( 0, -1, 5, 'invalid', 1.5 ) {
		$q->param( pos => $pos );
		ok( !$plugin->_get_site_members($resource), "Invalid position $pos rejected" );
	}
	$q->param( pos => 1 );
	foreach my $residue ( 'AA', '<', q() ) {
		$q->param( residue => $residue );
		ok( !$plugin->_get_site_members($resource), 'Invalid residue rejected' );
	}
	$q->param( residue => 'A' );
	$q->param( limit   => 201 );
	ok( !$plugin->_get_site_members($resource), 'Excessive page size rejected' );
	$q->param( limit  => 50 );
	$q->param( offset => -1 );
	ok( !$plugin->_get_site_members($resource), 'Negative offset rejected' );
};
subtest 'Alignment sequence window' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( start => 2 );
	$q->param( width => 2 );
	$q->param( limit => 2 );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'start'},            2, 'Correct start' );
	is( $result->{'end'},              3, 'Correct end' );
	is( $result->{'alignment_length'}, 4, 'Full alignment length' );
	is( $result->{'total_records'},    3, 'Three alignment records' );
	is_deeply(
		$result->{'records'},
		[ { id => '10', sequence => 'CG' }, { id => '2', sequence => '-G' } ],
		'Correct sequence fragments'
	);
	$q->param( start => 4 );
	$q->param( width => 50 );
	$result = $plugin->_get_sequence_window($resource);
	is( $result->{'end'},                        4,   'Window truncated at alignment end' );
	is( $result->{'width'},                      1,   'Actual window width returned' );
	is( $result->{'records'}->[0]->{'sequence'}, 'T', 'Final residue returned' );
};
subtest 'Site-filtered sequence window' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( pos     => 2 );
	$q->param( residue => '-' );
	$q->param( start   => 3 );
	$q->param( width   => 2 );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'}, 1, 'One matching record' );
	is_deeply(
		$result->{'records'},
		[ { id => '2', sequence => 'GT' } ],
		'Filter position independent of displayed window'
	);
};
subtest 'Protein sequence window' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	$plugin->{'cgi'}->param( start => 2 );
	$plugin->{'cgi'}->param( width => 2 );
	my $result = $plugin->_get_sequence_window($resource);
	is_deeply(
		$result->{'records'},
		[
			{
				id           => 'protein_1',
				sequence     => 'KA',
				allele_count => 3
			},
			{
				id           => 'protein_2',
				sequence     => 'KV',
				allele_count => 1
			}
		],
		'Protein fragments include allele membership counts'
	);
};
subtest 'Invalid sequence window parameters' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( start => 5 );
	ok( !$plugin->_get_sequence_window($resource), 'Start beyond alignment rejected' );
	$q->param( start => 1 );
	$q->param( width => 5001 );
	ok( !$plugin->_get_sequence_window($resource), 'Excessive window width rejected' );
	$q->param( width => 50 );
	$q->param( limit => 101 );
	ok( !$plugin->_get_sequence_window($resource), 'Excessive row count rejected' );
};
subtest 'Large sequence windows and rendering limits' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $q        = $plugin->{'cgi'};
	my $resource = {
		locus     => 'test_locus',
		operation => 'align',
		data_type => 'DNA',
		records   => [ map { +{ id => "$_", sequence => 'ACGT' x 1250 } } 1 .. 100 ]
	};
	my @cases = (
		[ 200,  100, 1 ],
		[ 500,  100, 1 ],
		[ 1000, 50,  1 ],
		[ 1000, 51,  0 ],
		[ 2500, 20,  1 ],
		[ 2500, 21,  0 ],
		[ 5000, 10,  1 ],
		[ 5000, 11,  0 ],
		[ 5001, 1,   0 ]
	);
	foreach my $case (@cases) {
		my ( $width, $limit, $valid ) = @$case;
		$q->param( start => 1 );
		$q->param( width => $width );
		$q->param( limit => $limit );
		my $result = $plugin->_get_sequence_window($resource);
		is( $result ? 1 : 0, $valid, "Window $width with $limit rows" );
		next if !$result;
		is( scalar @{ $result->{'records'} },               $limit, 'Requested number of records returned' );
		is( length $result->{'records'}->[0]->{'sequence'}, $width, 'Complete requested sequence fragment returned' );
	}
};
subtest 'Sequence cell limit uses effective window width' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $q        = $plugin->{'cgi'};
	my $resource = {
		locus     => 'test_locus',
		operation => 'align',
		data_type => 'DNA',
		records   => [ map { +{ id => "$_", sequence => 'ACGT' x 150 } } 1 .. 100 ]
	};
	$q->param( start => 1 );
	$q->param( width => 1000 );
	$q->param( limit => 50 );
	my $result = $plugin->_get_sequence_window($resource);
	ok( $result, 'Large requested window accepted for short alignment' );
	is( $result->{'width'},               600, 'Effective width is alignment length' );
	is( scalar @{ $result->{'records'} }, 50,  'Fifty rows returned' );
	$q->param( limit => 100 );
	ok( !$plugin->_get_sequence_window($resource), 'Effective cell count above limit rejected' );
};
subtest 'Sequence Explorer offers whole alignment within width limit' => sub {
	my $plugin = make_plugin();
	foreach my $length ( 1482, 5000, 5001 ) {
		my $html = q();
		{
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->_print_sequence_explorer($length);
		}
		like( $html, qr/<option\ value="500">500\ positions<\/option>/x,    '500-position window available' );
		like( $html, qr/<option\ value="1000">1,000\ positions<\/option>/x, '1000-position window available' );
		is(
			$html =~ /Whole\ alignment/x ? 1 : 0,
			$length <= 5000              ? 1 : 0,
			"Whole alignment availability for length $length"
		);
		like( $html, qr/data-max-cells="50000"/x, 'Rendering limit supplied to JavaScript' );
	}
};
subtest 'Site profile allele identifiers' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	my $ids      = $plugin->_get_site_allele_ids(
		$resource,
		{
			position => 2,
			residue  => '-'
		}
	);
	is_deeply( $ids, ['2'], 'Correct allele selected for profile calculation' );
};
subtest 'Protein site profile allele identifiers' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	my $ids      = $plugin->_get_site_allele_ids(
		$resource,
		{
			position => 1,
			residue  => 'M'
		}
	);
	is_deeply( $ids, [ '1', '10', '2', '3' ], 'All constituent nucleotide alleles returned' );
	$ids = $plugin->_get_site_allele_ids(
		$resource,
		{
			position => 3,
			residue  => 'V'
		}
	);
	is_deeply( $ids, ['3'], 'Only alleles encoding matching protein returned' );
};
subtest 'Empty site profile membership' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	is_deeply(
		$plugin->_get_site_allele_ids(
			$resource,
			{
				position => 1,
				residue  => 'G'
			}
		),
		[],
		'No matching allele definitions'
	);
};
subtest 'Site profile response' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	$plugin->{'cgi'}->param( pos     => 3 );
	$plugin->{'cgi'}->param( residue => 'V' );
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_get_site_profile_counts = sub {
			my ( $self, $locus, $ids ) = @_;
			is( $locus, 'test_locus', 'Correct locus' );
			is_deeply( $ids, ['3'], 'Correct nucleotide allele identifiers' );
			return [
				{
					scheme_id  => 1,
					name       => 'MLST',
					matching   => 25,
					total      => 100,
					proportion => 0.25
				}
			];
		};
		my $result = $plugin->_get_site_profiles($resource);
		is( $result->{'status'},                        'ok', 'Successful profile response' );
		is( $result->{'allele_count'},                  1,    'One matching allele' );
		is( $result->{'profiles'}->[0]->{'proportion'}, 0.25, 'Correct profile proportion' );
	}
};
subtest 'Filtered protein sequence navigation' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( pos     => 3 );
	$q->param( residue => 'V' );
	$q->param( start   => 1 );
	$q->param( width   => 1 );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'}, 1, 'One protein matches selected residue' );
	is_deeply(
		$result->{'records'},
		[
			{
				id           => 'protein_2',
				sequence     => 'M',
				allele_count => 1
			}
		],
		'Matching protein returned outside filter position'
	);
	$q->param( start => 2 );
	$result = $plugin->_get_sequence_window($resource);
	is_deeply(
		$result->{'records'},
		[
			{
				id           => 'protein_2',
				sequence     => 'K',
				allele_count => 1
			}
		],
		'Protein filter retained when navigating alignment'
	);
};
subtest 'Explicit allele sequence selection' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( selection_mode => 'alleles' );
	$q->param( sequence_ids   => "1\n10\n1\n999" );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'}, 2, 'Two matching alleles' );
	is_deeply(
		$result->{'records'},
		[ { id => '10', sequence => 'ACGT' }, { id => '1', sequence => 'AGGT' } ],
		'Selected records returned in alignment order'
	);
	is_deeply( $result->{'missing_ids'}, ['999'], 'Missing allele identifier reported' );
};
subtest 'Protein selection by nucleotide allele' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( selection_mode => 'alleles' );
	$q->param( sequence_ids   => "1\n2\n10\n999" );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'}, 1, 'Multiple alleles encoding one protein deduplicated' );
	is_deeply(
		$result->{'records'},
		[
			{
				id           => 'protein_1',
				sequence     => 'MKA',
				allele_count => 3
			}
		],
		'Correct protein group returned'
	);
	is_deeply( $result->{'missing_ids'}, ['999'], 'Missing nucleotide allele reported' );
};
subtest 'Explicit protein group selection' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( selection_mode => 'proteins' );
	$q->param( sequence_ids   => 'protein_2 protein_999' );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'},        1,           'One matching protein' );
	is( $result->{'records'}->[0]->{'id'}, 'protein_2', 'Correct protein group' );
	is_deeply( $result->{'missing_ids'}, ['protein_999'], 'Unknown protein group reported' );
};
subtest 'Invalid explicit sequence selection' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( selection_mode => 'proteins' );
	$q->param( sequence_ids   => 'protein_1' );
	ok( !$plugin->_get_sequence_window($resource), 'Protein group selection rejected for nucleotide alignment' );
	$q->param( selection_mode => 'alleles' );
	$q->param( sequence_ids   => q() );
	ok( !$plugin->_get_sequence_window($resource), 'Empty identifier list rejected' );
	$q->param( sequence_ids => join q( ), 1 .. 1001 );
	ok( !$plugin->_get_sequence_window($resource), 'Excessive identifier count rejected' );
	$q->param( sequence_ids => '1' );
	$q->param( pos          => 1 );
	$q->param( residue      => 'A' );
	ok( !$plugin->_get_sequence_window($resource), 'Combined explicit and residue filters rejected' );
};
subtest 'Explicit sequence selection pagination' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( selection_mode => 'alleles' );
	$q->param( sequence_ids   => '1 2 10 999' );
	$q->param( limit          => 1 );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'},       3, 'Three matching records' );
	is( scalar @{ $result->{'records'} }, 1, 'One displayed record' );
	is_deeply( $result->{'missing_ids'}, ['999'], 'Off-page alleles not reported as missing' );
};
subtest 'Allele information links' => sub {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'dbtype'}      = 'sequences';
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	my $link = $plugin->_get_allele_info_link( 'test_locus', 'A&B' );
	like( $link, qr/page=alleleInfo/, 'Allele information page' );
	like( $link, qr/allele_id=A%26B/, 'Identifier URL encoded' );
	like( $link, qr/>A&amp;B</,       'Identifier HTML escaped' );
	like( $link, qr/target="_blank"/, 'Opens in new tab' );
	$plugin->{'system'}->{'dbtype'} = 'isolates';
	is( $plugin->_get_allele_info_link( 'test_locus', 'A&B' ), 'A&amp;B', 'No nomenclature link in isolate database' );
};
subtest 'Translation dashboard metrics' => sub {
	my $plugin  = make_plugin();
	my $summary = {
		allele_count            => 12,
		aligned_protein_count   => 3,
		translated_allele_count => 11,
		min_length              => 528,
		max_length              => 665,
		mean_length             => 581.75
	};
	my $metrics = $plugin->_get_translation_metrics($summary);
	my %values  = map { $_->[0] => $_->[1] } @$metrics;
	is( scalar @$metrics,                       6,         'Six translation metrics' );
	is( $values{'Allele definitions'},          12,        'Allele count' );
	is( $values{'Distinct non-empty proteins'}, 3,         'Protein count' );
	is( $values{'Mean alleles per protein'},    3.67,      'Mean representation' );
	is( $values{'Protein length range (aa)'},   '528-665', 'Length range' );
	is( $values{'Mean protein length (aa)'},    581.75,    'Mean length' );
	is( $values{'Non-empty translations'},      11,        'Translated allele count' );
};
subtest 'Empty translation dashboard metrics' => sub {
	my $plugin  = make_plugin();
	my $metrics = $plugin->_get_translation_metrics(
		{
			allele_count            => 5,
			aligned_protein_count   => 0,
			translated_allele_count => 0
		}
	);
	my %values = map { $_->[0] => $_->[1] } @$metrics;
	is( $values{'Distinct non-empty proteins'}, 0,   'Zero proteins' );
	is( $values{'Mean alleles per protein'},    '-', 'Undefined mean representation' );
	is( $values{'Protein length range (aa)'},   '-', 'Undefined length range' );
	is( $values{'Mean protein length (aa)'},    '-', 'Undefined mean length' );
};
subtest 'Translation quality dashboard metrics' => sub {
	my $plugin  = make_plugin();
	my $metrics = $plugin->_get_translation_quality_metrics(
		{
			empty_translation_count       => 1,
			alleles_with_internal_stops   => 2,
			alleles_with_terminal_stop    => 8,
			alleles_with_ambiguity        => 0,
			alleles_with_incomplete_codon => 3
		}
	);
	is_deeply(
		$metrics,
		[
			[ 'Empty translations',              1 ],
			[ 'Alleles with internal stops',     2 ],
			[ 'Alleles with terminal stops',     8 ],
			[ 'Alleles with ambiguous residues', 0 ],
			[ 'Alleles with incomplete codons',  3 ]
		],
		'All translation quality metrics preserved'
	);
};
subtest 'Complete residue allele membership' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( pos     => 1 );
	$q->param( residue => 'A' );
	$q->param( limit   => 1 );
	my $result = $plugin->_get_matching_alleles($resource);
	is( $result->{'status'},       'ok', 'Successful retrieval' );
	is( $result->{'allele_count'}, 3,    'Complete allele count' );
	is_deeply( $result->{'allele_ids'}, [ '1', '2', '10' ],
		'Complete membership returned independently of pagination' );
};
subtest 'Complete translated residue membership' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( pos     => 1 );
	$q->param( residue => 'M' );
	my $result = $plugin->_get_matching_alleles($resource);
	is( $result->{'allele_count'}, 4, 'Four constituent alleles' );
	is_deeply( $result->{'allele_ids'}, [ '1', '2', '3', '10' ], 'Complete nucleotide allele membership returned' );
};
subtest 'Complete protein group allele membership' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( group_id => 'protein_1' );
	my $result = $plugin->_get_matching_alleles($resource);
	is( $result->{'allele_count'}, 3, 'Three constituent alleles' );
	is_deeply( $result->{'allele_ids'}, [ '1', '2', '10' ], 'Complete protein group membership returned' );
	$q->param( group_id => 'protein_999' );
	ok( !$plugin->_get_matching_alleles($resource), 'Unknown protein group rejected' );
};
subtest 'Ambiguous matching allele request' => sub {
	my $plugin   = make_inspection_plugin('translate');
	my $resource = $plugin->_get_inspection_resource;
	my $q        = $plugin->{'cgi'};
	$q->param( group_id => 'protein_1' );
	$q->param( pos      => 1 );
	$q->param( residue  => 'M' );
	ok( !$plugin->_get_matching_alleles($resource), 'Combined site and protein group selection rejected' );
};
subtest 'Sort complete allele membership' => sub {
	my $plugin = make_inspection_plugin('align');
	$plugin->{'datastore'}->{'allele_id_format'} = 'text';
	my $ids = $plugin->_sort_matching_allele_ids( 'test_locus', [ 'allele-B', 'allele-A', 'allele-B' ] );
	is_deeply( $ids, [ 'allele-A', 'allele-B' ], 'Text identifiers sorted and deduplicated' );
};
subtest 'Empty complete allele membership' => sub {
	my $plugin   = make_inspection_plugin('align');
	my $resource = $plugin->_get_inspection_resource;
	$plugin->{'cgi'}->param( pos     => 1 );
	$plugin->{'cgi'}->param( residue => 'G' );
	my $result = $plugin->_get_matching_alleles($resource);
	is( $result->{'status'},       'ok', 'Valid empty selection' );
	is( $result->{'allele_count'}, 0,    'No matching alleles' );
	is_deeply( $result->{'allele_ids'}, [], 'Empty identifier list' );
};

sub make_isolate_dataset {
	return {
		locus     => 'test_locus',
		data_type => 'DNA',
		records   => [
			{
				id       => 'sequence_1',
				sequence => 'ATGAAA',
				weight   => 2
			}
		],
		membership => {
			sequence_1 => [
				{
					id         => '1:allele:1',
					isolate_id => 1,
					allele_id  => '1',
					source     => 'designation'
				},
				{
					id         => '2:allele:1',
					isolate_id => 2,
					allele_id  => '1',
					source     => 'designation'
				}
			]
		},
		counts => {
			distinct_sequences   => 1,
			sequence_occurrences => 2,
			isolate_count        => 2
		},
		selected_isolate_count => 2,
		excluded_isolate_count => 0
	};
}
subtest 'Isolate alignment submission data' => sub {
	my $plugin  = make_plugin();
	my $dataset = make_isolate_dataset();
	my $data    = $plugin->_get_alignment_submission_data( { dataset => $dataset }, $dataset->{'records'} );
	is_deeply( $data->{'input'},      $dataset->{'records'},    'Weighted sequence input retained' );
	is_deeply( $data->{'membership'}, $dataset->{'membership'}, 'Provenance stored separately' );
	is( $data->{'dataset_metadata'}->{'dataset_type'}, 'isolate_sequences', 'Dataset type recorded' );
	ok( !exists $data->{'dataset_metadata'}->{'records'},    'Metadata does not duplicate sequence records' );
	ok( !exists $data->{'dataset_metadata'}->{'membership'}, 'Metadata does not duplicate provenance' );
};
subtest 'Isolate provenance affects alignment fingerprint' => sub {
	my $plugin  = make_plugin();
	my $dataset = make_isolate_dataset();
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' },
		dataset    => $dataset
	};
	my $digest = $plugin->_get_alignment_digest( $context, $dataset->{'records'} );
	is( $plugin->_get_alignment_digest( $context, $dataset->{'records'} ),
		$digest, 'Unchanged dataset has stable fingerprint' );
	$dataset->{'membership'}->{'sequence_1'}->[0]->{'isolate_id'} = 27;
	isnt( $plugin->_get_alignment_digest( $context, $dataset->{'records'} ),
		$digest, 'Different isolate membership changes fingerprint' );
};
subtest 'Acquisition options affect alignment fingerprint' => sub {
	my $plugin  = make_plugin();
	my $dataset = make_isolate_dataset();
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' },
		dataset    => $dataset
	};
	my $digest = $plugin->_get_alignment_digest( $context, $dataset->{'records'} );
	$dataset->{'options'}->{'source'} = 'seqbin';
	isnt( $plugin->_get_alignment_digest( $context, $dataset->{'records'} ),
		$digest, 'Source preference affects fingerprint' );
};
subtest 'Ordinary allele alignment submission unchanged' => sub {
	my $plugin  = make_plugin();
	my $records = [ { id => '1', sequence => 'ATGAAA' } ];
	is_deeply(
		$plugin->_get_alignment_submission_data( {}, $records ),
		{ input => $records },
		'Existing allele submission structure retained'
	);
};
subtest 'Custom isolate selection' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'datastore'}->{'isolates'} = [ 1, 2, 3, 10 ];
	my $q = $plugin->{'cgi'};
	$q->param( selection          => 'custom' );
	$q->param( isolate_paste_list => "10\n2\n10" );
	my $selection = $plugin->_resolve_isolate_selection;
	is_deeply( $selection->{'isolate_ids'}, [ 2, 10 ], 'Isolate identifiers deduplicated and numerically sorted' );
	ok( !$selection->{'error'}, 'Valid selection accepted' );
};
subtest 'Inaccessible isolate selection' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $q      = $plugin->{'cgi'};
	$q->param( selection          => 'custom' );
	$q->param( isolate_paste_list => '1 999' );
	my $selection = $plugin->_resolve_isolate_selection;
	ok( $selection->{'error'}, 'Unavailable isolate rejected' );
	is_deeply( $selection->{'isolate_ids'}, [], 'Invalid selection is not partially applied' );
};
subtest 'Isolate selection independent of locus' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $q      = $plugin->{'cgi'};
	$q->param( selection          => 'custom' );
	$q->param( isolate_paste_list => '1 2' );
	$q->param( selection_locus    => 'abcZ' );
	$q->param( locus              => 'adk' );
	my $selection = $plugin->_resolve_isolate_selection;
	is( $selection->{'mode'}, 'custom', 'Custom selection retained' );
	is_deeply( $selection->{'isolate_ids'}, [ 1, 2 ], 'Selected isolates retained when changing locus' );
};

sub make_versioned_isolate_plugin {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'dbtype'}              = 'isolates';
	$plugin->{'system'}->{'view'}                = 'isolates';
	$plugin->{'datastore'}->{'isolates'}         = [ 1, 2, 3 ];
	$plugin->{'datastore'}->{'current_isolates'} = [ 2, 3 ];
	return $plugin;
}
subtest 'Default isolate selection excludes historical versions' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $selection = $plugin->_resolve_isolate_selection;
	is_deeply( $selection->{'isolate_ids'}, [ 2, 3 ], 'Only current isolates selected by default' );
};
subtest 'All isolates excludes historical versions' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'cgi'}->param( selection => 'all' );
	my $selection = $plugin->_resolve_isolate_selection;
	is_deeply( $selection->{'isolate_ids'}, [ 2, 3 ], 'Explicit all selection includes current isolates only' );
};
subtest 'Custom selection permits historical versions' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'cgi'}->param( selection          => 'custom' );
	$plugin->{'cgi'}->param( isolate_paste_list => '1 3' );
	my $selection = $plugin->_resolve_isolate_selection;
	is_deeply( $selection->{'isolate_ids'}, [ 1, 3 ], 'Explicitly selected historical version retained' );
	ok( !$selection->{'error'}, 'Historical selection accepted' );
};
subtest 'Query selection permits historical versions' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'cgi'}->param( selection  => 'query' );
	$plugin->{'cgi'}->param( query_file => 'test_query' );
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_get_requested_isolate_ids = sub {
			return [ 1, 3 ];
		};
		my $selection = $plugin->_resolve_isolate_selection;
		is_deeply( $selection->{'isolate_ids'}, [ 1, 3 ], 'Historical version retained from originating query' );
		ok( !$selection->{'error'}, 'Query selection accepted' );
	}
};
subtest 'Inaccessible historical isolate rejected' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'datastore'}->{'isolates'} = [ 2, 3 ];
	$plugin->{'cgi'}->param( selection          => 'custom' );
	$plugin->{'cgi'}->param( isolate_paste_list => '1 3' );
	my $selection = $plugin->_resolve_isolate_selection;
	ok( $selection->{'error'}, 'Inaccessible historical isolate rejected' );
	is_deeply( $selection->{'isolate_ids'}, [], 'Invalid selection not partially applied' );
};
subtest 'Small custom selection uses targeted visibility query' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $datastore = $plugin->{'datastore'};
	$datastore->{'isolates'} = [ 1 .. 100_000 ];
	my $q = $plugin->{'cgi'};
	$q->param( selection          => 'custom' );
	$q->param( isolate_paste_list => "10\n2\n10" );
	my $selection = $plugin->_resolve_isolate_selection;
	is_deeply( $selection->{'isolate_ids'}, [ 2, 10 ], 'Requested isolates selected' );
	ok( !$selection->{'error'}, 'No selection error' );
	is( $datastore->{'visibility_queries'}, 1, 'Single targeted visibility query' );
	is_deeply( $datastore->{'visibility_params'}, [ 10, 2 ], 'Only requested identifiers queried' );
	is( $datastore->{'current_isolate_queries'} // 0, 0, 'No current isolate list retrieved' );
	is( $datastore->{'isolate_count_queries'}   // 0, 0, 'No count required during validation' );
};
subtest 'Small query selection uses targeted visibility query' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $datastore = $plugin->{'datastore'};
	$datastore->{'isolates'} = [ 1 .. 100_000 ];
	$plugin->{'cgi'}->param( query_file => 'BIGSdb123.txt' );
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_get_requested_isolate_ids = sub {
			return [ 3, 1, 3 ];
		};
		my $selection = $plugin->_resolve_isolate_selection;
		is( $selection->{'mode'}, 'query', 'Query mode recognised' );
		is_deeply( $selection->{'isolate_ids'}, [ 1, 3 ], 'Query identifiers retained' );
		ok( !$selection->{'error'}, 'No selection error' );
	}
	is( $datastore->{'visibility_queries'}, 1, 'Single targeted visibility query' );
	is_deeply( $datastore->{'visibility_params'}, [ 3, 1 ], 'Only query result identifiers validated' );
	is( $datastore->{'current_isolate_queries'} // 0, 0, 'No current isolate list retrieved' );
};
subtest 'Default selection avoids redundant visibility query' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $datastore = $plugin->{'datastore'};
	my $selection = $plugin->_resolve_isolate_selection;
	is( $selection->{'mode'}, 'all', 'Default all selection' );
	is_deeply( $selection->{'isolate_ids'}, [ 2, 3 ], 'Current isolates selected' );
	is( $datastore->{'current_isolate_queries'}, 1, 'Current isolate list retrieved once' );
	is( $datastore->{'visibility_queries'}    // 0, 0, 'No additional visibility query' );
	is( $datastore->{'isolate_count_queries'} // 0, 0, 'No accessible isolate count required' );
};
subtest 'Empty custom isolate selection' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $datastore = $plugin->{'datastore'};
	$plugin->{'cgi'}->param( selection          => 'custom' );
	$plugin->{'cgi'}->param( isolate_paste_list => q() );
	my $selection = $plugin->_resolve_isolate_selection;
	is_deeply( $selection->{'isolate_ids'}, [], 'Empty selection retained' );
	ok( !$selection->{'error'}, 'No validation error' );
	is( $datastore->{'visibility_queries'} // 0, 0, 'No visibility query required' );
};
subtest 'Malformed custom isolate selection' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $datastore = $plugin->{'datastore'};
	$plugin->{'cgi'}->param( selection          => 'custom' );
	$plugin->{'cgi'}->param( isolate_paste_list => '1 abc 2147483648' );
	my $selection = $plugin->_resolve_isolate_selection;
	ok( $selection->{'error'}, 'Malformed identifiers rejected' );
	is_deeply( $selection->{'isolate_ids'},       [],  'No partial selection' );
	is_deeply( $datastore->{'visibility_params'}, [1], 'Only valid integer identifier passed to datastore' );
};
subtest 'Accessible isolate count' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $datastore = $plugin->{'datastore'};
	is( $plugin->_get_available_isolate_count, 3, 'Accessible historical isolates included in total' );
	is( $datastore->{'isolate_count_queries'}, 1, 'Single count query' );
	is( $datastore->{'visibility_queries'}      // 0, 0, 'No identifier validation query' );
	is( $datastore->{'current_isolate_queries'} // 0, 0, 'No identifier list retrieved' );
};
subtest 'Alignment membership visibility validation' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $datastore = $plugin->{'datastore'};
	my $job_id    = 'BIGSdb_12345';
	my $dataset   = make_isolate_dataset();
	$plugin->{'jobManager'}->{'data'}->{$job_id}->{'membership'} =
	  $dataset->{'membership'};
	ok( $plugin->_is_isolate_alignment_accessible($job_id), 'Alignment with accessible isolate membership accepted' );
	is( $datastore->{'visibility_queries'}, 1, 'Single targeted visibility query' );
	is_deeply(
		[ sort { $a <=> $b } @{ $datastore->{'visibility_params'} } ],
		[ 1, 2 ],
		'Only alignment member isolates validated'
	);
	$datastore->{'isolates'} = [ 2, 3 ];
	ok( !$plugin->_is_isolate_alignment_accessible($job_id), 'Alignment rejected after isolate visibility changes' );
	is( $datastore->{'visibility_queries'}, 2, 'Visibility checked again' );
};
subtest 'Missing alignment membership rejected' => sub {
	my $plugin = make_versioned_isolate_plugin();
	ok( !$plugin->_is_isolate_alignment_accessible('BIGSdb_12345'), 'Missing membership resource rejected' );
	is( $plugin->{'datastore'}->{'visibility_queries'} // 0, 0, 'No visibility query for missing membership' );
};
subtest 'No implicit locus selection' => sub {
	my $plugin = make_plugin();
	my $loci   = [qw(first_locus second_locus)];
	ok( !defined $plugin->_get_selected_locus($loci),     'Missing locus does not select first locus' );
	ok( !defined scalar $plugin->{'cgi'}->param('locus'), 'No implicit locus added to CGI parameters' );
};
subtest 'Empty locus selection' => sub {
	my $plugin = make_plugin();
	$plugin->{'cgi'}->param( locus => q() );
	ok( !defined $plugin->_get_selected_locus( [qw(first_locus second_locus)] ),
		'Empty locus does not select first locus' );
};
subtest 'Explicit locus selection' => sub {
	my $plugin = make_plugin();
	$plugin->{'cgi'}->param( locus => 'second_locus' );
	is( $plugin->_get_selected_locus( [qw(first_locus second_locus)] ), 'second_locus', 'Explicit locus retained' );
};
subtest 'Explicit common name locus selection' => sub {
	my $plugin = make_plugin();
	$plugin->{'cgi'}->param( locus => 'test_locus' );
	is( $plugin->_get_selected_locus( ['cn_test_locus'] ), 'test_locus', 'Underlying locus identifier returned' );
	is( scalar $plugin->{'cgi'}->param('locus'), 'cn_test_locus', 'Display identifier retained in CGI parameters' );
};
subtest 'Invalid locus does not fall back to first locus' => sub {
	my $plugin = make_plugin();
	$plugin->{'cgi'}->param( locus => 'unavailable_locus' );
	ok( !defined $plugin->_get_selected_locus( [qw(first_locus second_locus)] ), 'Unavailable locus rejected' );
};
subtest 'Initial page does not perform analysis' => sub {
	foreach my $dbtype (qw(sequences isolates)) {
		my $plugin = make_plugin();
		$plugin->{'system'}->{'dbtype'} = $dbtype;
		my $html = q();
		{
			no warnings 'redefine';
			local *BIGSdb::Plugins::LocusExplorer::_run_isolate_analysis = sub {
				fail('Isolate analysis must not run without a locus');
				return;
			};
			local *BIGSdb::Plugins::LocusExplorer::_run_allele_analysis = sub {
				fail('Allele analysis must not run without a locus');
				return;
			};
			local *MockAsyncDatastore::get_locus_info = sub {
				fail('Locus metadata must not be retrieved without a locus');
				return;
			};
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->run;
		}
		like( $html, qr/locus_explorer_initial_form/x, "Initial selection form displayed for $dbtype" );
		like( $html, qr/Select\ a\ locus\.\.\./x,      "Locus placeholder displayed for $dbtype" );
		unlike( $html, qr/locus_explorer_form/x, "Analytical form not displayed for $dbtype" );
		like( $html, qr/id="resultspanel"/x, "Information panel displayed for $dbtype" );
		unlike( $html, qr/le_feature_grid/x, "Obsolete feature cards not rendered for $dbtype" );
		foreach my $feature ( 'Overview', 'Variation', 'Codon usage', 'Translation' ) {
			like( $html, qr{<strong>\Q$feature\E:</strong>}x, "$feature described for $dbtype" );
		}
	}
};
subtest 'Initial selection preserves originating query' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $q      = $plugin->{'cgi'};
	$q->param( query_file => 'BIGSdb123.txt' );
	$q->param( selection  => 'query' );
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->run;
	}
	like( $html, qr/name="query_file"[^>]*value="BIGSdb123\.txt"/x, 'Originating query file preserved' );
	like( $html, qr/name="selection"[^>]*value="query"/x,           'Query selection mode preserved' );
	is( $plugin->{'datastore'}->{'visibility_queries'} // 0,
		0, 'No isolate visibility validation before locus selection' );
	is( $plugin->{'datastore'}->{'current_isolate_queries'} // 0,
		0, 'No current isolate retrieval before locus selection' );
};

sub make_acquisition_context {
	return {
		locus      => 'test_locus',
		locus_info => {
			data_type => 'DNA'
		},
		selection => {
			mode        => 'custom',
			isolate_ids => [ 1, 2, 3 ]
		},
		analysis => 'overview'
	};
}

sub make_acquisition_plugin {
	my ($status)   = @_;
	my $plugin     = make_versioned_isolate_plugin();
	my $job_id     = 'BIGSdb_12345';
	my $manager    = $plugin->{'jobManager'};
	my $submission = $plugin->_get_acquisition_submission( make_acquisition_context() );
	$manager->{'jobs'}->{$job_id}->{'module'} = 'SequenceAcquisition';
	$manager->{'jobs'}->{$job_id}->{'status'} = $status;
	$manager->{'params'}->{$job_id}           = $submission->{'parameters'};
	$manager->{'data'}->{$job_id}             = { isolate_ids => [ 1, 2, 3 ] };

	if ( $status eq 'finished' ) {
		my $dataset  = make_isolate_dataset();
		my $metadata = $plugin->_get_dataset_metadata($dataset);
		$metadata->{'selected_isolate_count'}               = 3;
		$metadata->{'excluded_isolate_count'}               = 1;
		$manager->{'data'}->{$job_id}->{'input'}            = $dataset->{'records'};
		$manager->{'data'}->{$job_id}->{'membership'}       = $dataset->{'membership'};
		$manager->{'data'}->{$job_id}->{'dataset_metadata'} = $metadata;
	}
	$plugin->{'cgi'}->param( job_id => $job_id );
	return ( $plugin, $job_id );
}
subtest 'Acquisition submission contains selected isolates' => sub {
	my $plugin     = make_versioned_isolate_plugin();
	my $submission = $plugin->_get_acquisition_submission( make_acquisition_context() );
	is( $submission->{'module'},       'SequenceAcquisition', 'Acquisition service selected' );
	is( $submission->{'dbase_config'}, 'test_db',             'Database instance retained' );
	is( $submission->{'username'},     'test_user',           'Username retained' );
	is_deeply( $submission->{'data'}->{'isolate_ids'}, [ 1, 2, 3 ], 'Complete isolate selection submitted' );
	is( $submission->{'parameters'}->{'selection_digest'}, sha256_hex('1,2,3'), 'Selection digest calculated' );
	is( $submission->{'parameters'}->{'owner_type'},       'user',              'Resource owner retained' );
	ok( !exists $submission->{'data'}->{'input'}, 'Sequences not acquired by web request' );
};
subtest 'Acquisition fingerprint independent of analysis' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $context = make_acquisition_context();
	my $first   = $plugin->_get_acquisition_submission($context);
	$context->{'analysis'}          = 'translate';
	$context->{'weighting'}         = 'distinct_proteins';
	$context->{'translation_table'} = 4;
	my $second = $plugin->_get_acquisition_submission($context);
	is_deeply(
		$first->{'parameters'},
		$second->{'parameters'},
		'Analytical options do not affect acquisition parameters'
	);
};
subtest 'Different isolate selections have different digests' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $context = make_acquisition_context();
	my $first   = $plugin->_get_acquisition_submission($context);
	$context->{'selection'}->{'isolate_ids'} = [ 1, 2, 4 ];
	my $second = $plugin->_get_acquisition_submission($context);
	isnt(
		$first->{'parameters'}->{'selection_digest'},
		$second->{'parameters'}->{'selection_digest'},
		'Different isolate selection changes digest'
	);
};
subtest 'Acquisition job submitted asynchronously' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->_start_acquisition( make_acquisition_context() );
	is( $plugin->{'jobManager'}->{'add_job_calls'}, 1,              'Acquisition job submitted' );
	is( $plugin->{'waiting_job'},                   'BIGSdb_67890', 'Waiting interface displayed' );
	is( $plugin->{'waiting_count'},                 3,              'Isolate count retained' );
	ok( $plugin->{'waiting_options'}->{'acquisition'}, 'Acquisition waiting mode' );
};
subtest 'Pending acquisition reused' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('started');
	$plugin->{'jobManager'}->{'reusable_jobs'} = [$job_id];
	$plugin->_start_acquisition( make_acquisition_context() );
	is( $plugin->{'waiting_job'},                        $job_id, 'Existing acquisition monitored' );
	is( $plugin->{'jobManager'}->{'add_job_calls'} // 0, 0,       'No duplicate submission' );
};
subtest 'Acquisition job authorisation' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('started');
	ok( $plugin->_get_authorised_acquisition_job($job_id), 'Owned acquisition job accepted' );
	ok( !$plugin->_get_authorised_alignment_job($job_id),  'Acquisition job cannot be used as an alignment job' );
	is( $plugin->{'datastore'}->{'visibility_queries'} // 0,
		0, 'Status authorisation does not validate complete isolate list' );
};
subtest 'Acquisition from another database rejected' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	$plugin->{'jobManager'}->{'jobs'}->{$job_id}->{'dbase_config'} = 'other_db';
	ok( !$plugin->_get_authorised_acquisition_job($job_id), 'Incorrect database instance rejected' );
};
subtest 'Acquisition owned by another user rejected' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	$plugin->{'jobManager'}->{'jobs'}->{$job_id}->{'username'} = 'other_user';
	ok( !$plugin->_get_authorised_acquisition_job($job_id), 'Incorrect username rejected' );
};
subtest 'Acquisition from another set rejected' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	$plugin->{'jobManager'}->{'params'}->{$job_id}->{'set_id'} = 99;
	ok( !$plugin->_get_authorised_acquisition_job($job_id), 'Incorrect set rejected' );
};
subtest 'Acquisition status polling' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('started');
	$plugin->{'jobManager'}->{'jobs'}->{$job_id}->{'stage'} =
	  'Retrieving isolate sequences';
	my $json = q();
	{
		open( my $fh, '>', \$json ) or die $!;
		local *STDOUT = $fh;
		$plugin->_analysis_status;
	}
	is_deeply(
		decode_json($json),
		{
			status => 'running',
			stage  => 'Retrieving isolate sequences'
		},
		'Acquisition stage returned'
	);
	is( $plugin->{'datastore'}->{'visibility_queries'} // 0, 0, 'No isolate visibility query during polling' );
};
subtest 'Completed acquisition metadata retrieved' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $task     = $plugin->_get_authorised_acquisition_job($job_id);
	my $metadata = $plugin->_get_acquisition_metadata( $job_id, $task );
	ok( $metadata, 'Completed dataset metadata available' );
	is( $metadata->{'selected_isolate_count'},                3, 'Original selection count retained' );
	is( $metadata->{'excluded_isolate_count'},                1, 'Excluded isolate count retained' );
	is( $plugin->{'datastore'}->{'visibility_count_queries'}, 1, 'Complete selection validated using scalar count' );
	is( $plugin->{'datastore'}->{'visibility_queries'} // 0,  0, 'No isolate identifier list retrieved' );
};
subtest 'Completed acquisition rejected after visibility changes' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');

	#Isolate 3 did not contribute a sequence but was in the selection.
	$plugin->{'datastore'}->{'isolates'} = [ 1, 2 ];
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	ok(
		!$plugin->_get_acquisition_metadata( $job_id, $task ),
		'Dataset rejected when an excluded isolate becomes inaccessible'
	);
};
subtest 'Incomplete acquisition resources rejected' => sub {
	foreach my $key (qw(isolate_ids input membership dataset_metadata)) {
		my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
		delete $plugin->{'jobManager'}->{'data'}->{$job_id}->{$key};
		my $task = $plugin->_get_authorised_acquisition_job($job_id);
		ok( !$plugin->_get_acquisition_metadata( $job_id, $task ), "Dataset rejected when $key is missing" );
	}
};
subtest 'Legacy acquisition metadata rejected' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	$plugin->{'jobManager'}->{'data'}->{$job_id}->{'dataset_metadata'}->{'version'} = 1;
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	ok( !$plugin->_get_acquisition_metadata( $job_id, $task ), 'Legacy acquisition metadata rejected' );
};
subtest 'Legacy acquisition job not reused' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $manager = $plugin->{'jobManager'};
	$manager->{'reusable_jobs'} = [$job_id];
	$manager->{'params'}->{$job_id}->{'dataset_version'} = 1;
	ok( !$plugin->_get_authorised_acquisition_job($job_id), 'Legacy acquisition job not authorised' );
	$plugin->_start_acquisition( make_acquisition_context() );
	is( $manager->{'add_job_calls'}, 1,              'New designation-only acquisition submitted' );
	is( $plugin->{'waiting_job'},    'BIGSdb_67890', 'New acquisition monitored' );
};
subtest 'Acquisition submission uses designation-only resource version' => sub {
	my $plugin     = make_versioned_isolate_plugin();
	my $submission = $plugin->_get_acquisition_submission( make_acquisition_context() );
	is( $submission->{'parameters'}->{'dataset_version'}, 2, 'New dataset version' );
	ok( !exists $submission->{'parameters'}->{'source'},              'No source preference' );
	ok( !exists $submission->{'parameters'}->{'exclude_incompletes'}, 'No tag filtering option' );
};
subtest 'Acquisition selection digest mismatch rejected' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	$plugin->{'jobManager'}->{'data'}->{$job_id}->{'isolate_ids'} = [ 1, 2 ];
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	ok( !$plugin->_get_acquisition_metadata( $job_id, $task ), 'Modified isolate selection rejected' );
};
subtest 'Running acquisition results unavailable' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('started');
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	ok( !$plugin->_get_acquisition_metadata( $job_id, $task ), 'Results unavailable until job finishes' );
};
subtest 'Acquisition summary rendered through AJAX endpoint' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_analysis_results;
	}
	like( $html, qr/isolate_dataset_summary/x,        'Acquisition summary rendered' );
	like( $html, qr/Sequence\ acquisition\ summary/x, 'Acquisition summary heading displayed' );
};
subtest 'Acquisition summary does not decode sequences or membership' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	{
		no warnings 'redefine';
		local *MockAsyncJobManager::get_job_data = sub {
			my ( $self, $id, $key ) = @_;
			die "Unexpected resource decoding: $key"
			  if $key eq 'input' || $key eq 'membership';
			return $self->{'data'}->{$id}->{$key};
		};
		ok(
			$plugin->_get_acquisition_metadata( $job_id, $task ),
			'Summary metadata retrieved without decoding large resources'
		);
	}
};

sub make_weighted_overview_dataset {
	return {
		locus     => 'test_locus',
		data_type => 'DNA',
		records   => [
			{
				id       => 'sequence_1',
				sequence => 'AAAA',
				weight   => 9
			},
			{
				id       => 'sequence_2',
				sequence => 'GGGGGG',
				weight   => 1
			}
		],
		counts => {
			isolate_count        => 10,
			sequence_occurrences => 10,
			distinct_sequences   => 2
		},
		selected_isolate_count => 10,
		excluded_isolate_count => 0
	};
}
subtest 'Isolate weighting selection' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $q      = $plugin->{'cgi'};
	is( $plugin->_get_isolate_weighting, 'occurrences', 'Default occurrence weighting' );
	$q->param( weighting => 'distinct_sequences' );
	is( $plugin->_get_isolate_weighting, 'distinct_sequences', 'Distinct sequence weighting accepted' );
	$q->param( weighting => 'invalid' );
	is( $plugin->_get_isolate_weighting, 'occurrences', 'Invalid weighting falls back to default' );
};
subtest 'Distinct sequence weighting does not modify acquired records' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $dataset = make_weighted_overview_dataset();
	my $records = $plugin->_get_weighted_dataset_records( $dataset, 'distinct_sequences' );
	is_deeply( [ map { $_->{'weight'} } @$records ], [ 1, 1 ], 'Each distinct sequence contributes once' );
	is_deeply( [ map { $_->{'weight'} } @{ $dataset->{'records'} } ], [ 9, 1 ],
		'Original occurrence weights retained' );
};
subtest 'Occurrence weighted isolate Overview' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $dataset  = make_weighted_overview_dataset();
	my $overview = $plugin->_get_isolate_overview_data( $dataset, 'occurrences' );
	my $stats    = $overview->{'stats'};
	is( $stats->{'record_count'},   2,   'Two grouped records' );
	is( $stats->{'sequence_count'}, 10,  'Ten allele occurrences' );
	is( $stats->{'mean_length'},    4.2, 'Occurrence weighted mean length' );
	is( $stats->{'median_length'},  4,   'Occurrence weighted median length' );
	is_deeply( $stats->{'length_counts'}, { 4 => 9, 6 => 1 }, 'Occurrence weighted length distribution' );
	is( $stats->{'mean_gc_proportion'},   0.1, 'Occurrence weighted mean GC content' );
	is( $stats->{'median_gc_proportion'}, 0,   'Occurrence weighted median GC content' );
	cmp_ok( abs( $stats->{'gc_proportion'} - 6 / 42 ),
		'<', 1e-10, 'Aggregate GC calculated from weighted residue counts' );
	is( $stats->{'counts'}->{'A'}, 36, 'Weighted adenine count' );
	is( $stats->{'counts'}->{'G'}, 6,  'Weighted guanine count' );
};
subtest 'Distinct sequence weighted isolate Overview' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $dataset  = make_weighted_overview_dataset();
	my $overview = $plugin->_get_isolate_overview_data( $dataset, 'distinct_sequences' );
	my $stats    = $overview->{'stats'};
	is( $stats->{'record_count'},   2, 'Two grouped records' );
	is( $stats->{'sequence_count'}, 2, 'Two equally weighted sequences' );
	is( $stats->{'mean_length'},    5, 'Unweighted mean length' );
	is( $stats->{'median_length'},  5, 'Unweighted median length' );
	is_deeply( $stats->{'length_counts'}, { 4 => 1, 6 => 1 }, 'Distinct sequence length distribution' );
	is( $stats->{'mean_gc_proportion'},   0.5, 'Mean GC content' );
	is( $stats->{'median_gc_proportion'}, 0.5, 'Median GC content' );
	is( $stats->{'gc_proportion'},        0.6, 'Aggregate GC content' );
	is( $stats->{'counts'}->{'A'},        4,   'Adenine count' );
	is( $stats->{'counts'}->{'G'},        6,   'Guanine count' );
};
subtest 'Isolate Overview charts reflect weighting' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $dataset = make_weighted_overview_dataset();
	foreach my $weighting (qw(occurrences distinct_sequences)) {
		my $overview = $plugin->_get_isolate_overview_data( $dataset, $weighting );
		my %charts   = map { $_->{'id'} => $_ } @{ $overview->{'charts'} };
		my $label =
		  $weighting eq 'occurrences'
		  ? 'Allele occurrences'
		  : 'Distinct sequences';
		my $expected = $weighting eq 'occurrences' ? 10 : 2;
		is( $charts{'locus_length_chart'}->{'y_label'}, $label, "Length chart label for $weighting" );
		is( $charts{'locus_gc_chart'}->{'y_label'},     $label, "GC chart label for $weighting" );
		foreach my $id (qw(locus_length_chart locus_gc_chart)) {
			my $total = 0;
			$total += $_->{'value'} foreach @{ $charts{$id}->{'data'} };
			is( $total, $expected, "$id count total for $weighting" );
		}
		ok( exists $charts{'locus_composition_chart'},   'Residue composition chart available' );
		ok( !exists $charts{'locus_registration_chart'}, 'No allele registration chart for isolate dataset' );
	}
};
subtest 'Weighted peptide isolate Overview' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $dataset = make_weighted_overview_dataset();
	$dataset->{'data_type'} = 'peptide';
	$dataset->{'records'}   = [
		{ id => 'sequence_1', sequence => 'MKA',  weight => 3 },
		{ id => 'sequence_2', sequence => 'MKAA', weight => 1 }
	];
	{
		no warnings 'redefine';
		local *MockAsyncDatastore::get_locus_info = sub {
			return { data_type => 'peptide' };
		};
		my $overview = $plugin->_get_isolate_overview_data( $dataset, 'occurrences' );
		my $stats    = $overview->{'stats'};
		is( $stats->{'sequence_count'},    4,    'Four peptide occurrences' );
		is( $stats->{'mean_length'},       3.25, 'Weighted peptide length' );
		is( $stats->{'counts'}->{'M'},     4,    'Weighted methionine count' );
		is( $stats->{'counts'}->{'A'},     5,    'Weighted alanine count' );
		is( $stats->{'gc_sequence_count'}, 0,    'No peptide GC content' );
		my %charts = map { $_->{'id'} => $_ } @{ $overview->{'charts'} };
		ok( !exists $charts{'locus_gc_chart'},         'No peptide GC chart' );
		ok( exists $charts{'locus_composition_chart'}, 'Peptide composition chart' );
		is( $charts{'locus_length_chart'}->{'x_label'}, 'Sequence length (aa)', 'Peptide length units' );
	}
};
subtest 'Acquisition AJAX results include weighted Overview' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	$plugin->{'cgi'}->param( weighting => 'distinct_sequences' );
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_analysis_results;
	}
	like( $html, qr/isolate_dataset_summary/x,       'Acquisition summary rendered' );
	like( $html, qr/isolate_overview_summary/x,      'Overview rendered' );
	like( $html, qr/Distinct\ sequences\ analysed/x, 'Distinct sequence weighting applied' );
	like( $html, qr/locus_composition_chart/x,       'Composition chart rendered' );
};
subtest 'Isolate Overview does not decode membership' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	my $html = q();
	my $success;
	{
		no warnings 'redefine';
		local *MockAsyncJobManager::get_job_data = sub {
			my ( $self, $id, $key ) = @_;
			die 'Membership must not be decoded for Overview'
			  if $key eq 'membership';
			return $self->{'data'}->{$id}->{$key};
		};
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$success = $plugin->_print_completed_acquisition( $job_id, $task );
	}
	ok( $success, 'Overview rendered without membership' );
	like( $html, qr/isolate_overview_summary/x, 'Overview present' );
};
subtest 'Changing weighting reuses acquired dataset' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $manager = $plugin->{'jobManager'};
	$manager->{'reusable_jobs'} = [$job_id];
	foreach my $weighting (qw(occurrences distinct_sequences)) {
		$plugin->{'cgi'}->param( weighting => $weighting );
		my $html = q();
		{
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->_start_acquisition( make_acquisition_context() );
		}
		like( $html, qr/isolate_overview_summary/x, "Overview rendered for $weighting" );
		is( $manager->{'add_job_calls'} // 0, 0, "No new acquisition for $weighting" );
	}
};
subtest 'Completed acquisition reused' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $manager = $plugin->{'jobManager'};
	$manager->{'reusable_jobs'} = [$job_id];
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_start_acquisition( make_acquisition_context() );
	}
	like( $html, qr/isolate_dataset_summary/x,                           'Existing acquisition summary rendered' );
	like( $html, qr/Using\ a\ previously\ acquired\ sequence\ dataset/x, 'Dataset reuse reported' );
	is( $manager->{'add_job_calls'} // 0, 0, 'No new acquisition submitted' );
	ok( !defined $plugin->{'waiting_job'}, 'No waiting interface required' );
	is( $plugin->{'datastore'}->{'visibility_count_queries'}, 1, 'Current isolate visibility revalidated' );
};
subtest 'Acquired dataset reused across analytical operations' => sub {
	foreach my $analysis (qw(overview snp codon translate)) {
		my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
		my $manager = $plugin->{'jobManager'};
		$manager->{'reusable_jobs'} = [$job_id];
		my $context = make_acquisition_context();
		$context->{'analysis'} = $analysis;
		my $html = q();
		{
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->_start_acquisition($context);
		}
		like( $html, qr/isolate_dataset_summary/x, "Acquisition reused for $analysis" );
		is( $manager->{'add_job_calls'} // 0, 0, "No new acquisition for $analysis" );
	}
};
subtest 'Acquisition parameter compatibility' => sub {
	my $plugin     = make_versioned_isolate_plugin();
	my $submission = $plugin->_get_acquisition_submission( make_acquisition_context() );
	my $params     = $submission->{'parameters'};
	ok( $plugin->_acquisition_parameters_match( $params, {%$params} ), 'Identical acquisition parameters match' );
	my %changes = (
		locus            => 'different_locus',
		data_type        => 'peptide',
		dataset_type     => 'other_dataset',
		dataset_version  => 1,
		selection_digest => sha256_hex('1,2,4'),
		owner_type       => 'session',
		owner_digest     => 'different_session',
		set_id           => 99
	);
	foreach my $key ( sort keys %changes ) {
		my $modified = { %$params, $key => $changes{$key} };
		ok( !$plugin->_acquisition_parameters_match( $params, $modified ), "Different $key prevents reuse" );
	}
};
subtest 'Different selection prevents acquisition reuse' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $manager = $plugin->{'jobManager'};
	$manager->{'reusable_jobs'} = [$job_id];
	my $context = make_acquisition_context();
	$context->{'selection'}->{'isolate_ids'} = [ 1, 2 ];
	$plugin->_start_acquisition($context);
	is( $manager->{'add_job_calls'}, 1, 'Different selection submitted' );
	is( $plugin->{'waiting_count'},  2, 'New selection count retained' );
};
subtest 'Incomplete acquisition not reused' => sub {
	foreach my $key (qw(isolate_ids input membership dataset_metadata)) {
		my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
		my $manager = $plugin->{'jobManager'};
		$manager->{'reusable_jobs'} = [$job_id];
		delete $manager->{'data'}->{$job_id}->{$key};
		$plugin->_start_acquisition( make_acquisition_context() );
		is( $manager->{'add_job_calls'}, 1, "New acquisition submitted when $key is missing" );
	}
};
subtest 'Inaccessible acquisition not reused' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $manager = $plugin->{'jobManager'};
	$manager->{'reusable_jobs'} = [$job_id];
	$plugin->{'datastore'}->{'isolates'} = [ 1, 2 ];
	my $submission = $plugin->_get_acquisition_submission( make_acquisition_context() );
	ok( !$plugin->_reuse_acquisition( $submission, 3 ), 'Dataset with inaccessible isolate cannot be reused' );
};
subtest 'Acquisition with changed locus data type rejected' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $manager = $plugin->{'jobManager'};
	$manager->{'data'}->{$job_id}->{'dataset_metadata'}->{'data_type'} =
	  'peptide';
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	ok( !$plugin->_get_acquisition_metadata( $job_id, $task ), 'Incompatible locus data type rejected' );
};
subtest 'Refresh bypasses completed acquisition' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $manager = $plugin->{'jobManager'};
	$manager->{'reusable_jobs'} = [$job_id];
	$plugin->{'cgi'}->param( refresh_dataset => 1 );
	$plugin->_start_acquisition( make_acquisition_context() );
	is( $manager->{'add_job_calls'}, 1,              'Fresh acquisition submitted' );
	is( $plugin->{'waiting_job'},    'BIGSdb_67890', 'Fresh acquisition monitored' );
	is_deeply(
		$manager->{'submission'}->{'parameters'},
		$manager->{'params'}->{$job_id},
		'Refresh does not change acquisition fingerprint parameters'
	);
};
subtest 'Refresh reuses pending acquisition' => sub {
	foreach my $status (qw(submitted started)) {
		my ( $plugin, $job_id ) = make_acquisition_plugin($status);
		my $manager = $plugin->{'jobManager'};
		$manager->{'reusable_jobs'} = [$job_id];
		$plugin->{'cgi'}->param( refresh_dataset => 1 );
		$plugin->_start_acquisition( make_acquisition_context() );
		is( $plugin->{'waiting_job'},         $job_id, "Existing $status acquisition monitored" );
		is( $manager->{'add_job_calls'} // 0, 0,       'Refresh does not submit duplicate pending acquisition' );
	}
};
subtest 'Dataset refresh returns to Overview' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'cgi'}->param( analysis        => 'translate' );
	$plugin->{'cgi'}->param( refresh_dataset => 1 );
	is( $plugin->_get_requested_analysis( [qw(overview snp translate)] ), 'overview', 'Refresh selects Overview' );
};
subtest 'Acquired dataset loaded without membership' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	my $dataset;
	{
		no warnings 'redefine';
		local *MockAsyncJobManager::get_job_data = sub {
			my ( $self, $id, $key ) = @_;
			die 'Membership must not be decoded' if $key eq 'membership';
			return $self->{'data'}->{$id}->{$key};
		};
		$dataset = $plugin->_get_acquired_dataset( $job_id, $task );
	}
	ok( $dataset, 'Acquired dataset loaded' );
	is( $dataset->{'job_id'}, $job_id, 'Acquisition resource identifier retained' );
	is_deeply(
		$dataset->{'records'},
		$plugin->{'jobManager'}->{'data'}->{$job_id}->{'input'},
		'Grouped sequence records and weights retained'
	);
	ok( !exists $dataset->{'membership'}, 'Membership not loaded by default' );
};
subtest 'Acquired dataset loaded with membership' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $task    = $plugin->_get_authorised_acquisition_job($job_id);
	my $dataset = $plugin->_get_acquired_dataset( $job_id, $task, { membership => 1 } );
	ok( $dataset, 'Complete acquired dataset loaded' );
	is_deeply(
		$dataset->{'membership'},
		$plugin->{'jobManager'}->{'data'}->{$job_id}->{'membership'},
		'Complete sequence provenance retained'
	);
};
subtest 'Acquired dataset with inconsistent record count rejected' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $manager = $plugin->{'jobManager'};
	$manager->{'data'}->{$job_id}->{'input'} = [];
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	ok( !$plugin->_get_acquired_dataset( $job_id, $task ), 'Inconsistent sequence resource rejected' );
};
subtest 'Acquired dataset with invalid membership rejected' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $manager = $plugin->{'jobManager'};
	$manager->{'data'}->{$job_id}->{'membership'} = [];
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	ok( !$plugin->_get_acquired_dataset( $job_id, $task, { membership => 1 } ),
		'Invalid membership resource rejected' );
};
subtest 'Dashboard metric number formatting' => sub {
	my $plugin = make_plugin();
	my @cases  = (
		[ 100000,       '100,000',     'Large integer' ],
		[ 1234567,      '1,234,567',   'Multiple thousands separators' ],
		[ 999,          '999',         'Small integer' ],
		[ 1000,         '1,000',       'Thousands boundary' ],
		[ '1234.5678',  '1,234.5678',  'Fractional precision retained' ],
		[ '1234.00',    '1,234.00',    'Trailing decimal zeros retained' ],
		[ '51.20%',     '51.20%',      'Percentage retained' ],
		[ '1234.50%',   '1,234.50%',   'Large percentage' ],
		[ 0,            '0',           'Zero retained' ],
		[ '0.00',       '0.00',        'Decimal zero retained' ],
		[ '-1234.50',   '-1,234.50',   'Negative value' ],
		[ '+1234',      '+1,234',      'Explicit positive sign' ],
		[ '1,234',      '1,234',       'Already formatted value' ],
		[ 'N/A',        'N/A',         'Non-numerical value' ],
		[ '1.2e6',      '1.2e6',       'Scientific notation unchanged' ],
		[ '1234 bp',    '1,234 bp',    'Nucleotide length formatted' ],
		[ '1234 aa',    '1,234 aa',    'Peptide length formatted' ],
		[ '1234.50 bp', '1,234.50 bp', 'Mean length precision retained' ],
		[ undef,        '-',           'Undefined value' ]
	);
	foreach my $case (@cases) {
		my ( $input, $expected, $description ) = @$case;
		is( $plugin->_format_metric_value($input), $expected, $description );
	}
};
subtest 'Dashboard renders formatted and escaped metric values' => sub {
	my $plugin  = make_plugin();
	my $metrics = [
		[ 'Selected isolates', 100000 ],
		[ 'Mean length',       '1234.50' ],
		[ 'GC content',        '51.20%' ],
		[ 'Excluded isolates', 0 ],
		[ 'Unavailable',       undef ],
		[ '<Label>',           '<Value>' ]
	];
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_metrics($metrics);
	}
	foreach my $expected ( '100,000', '1,234.50', '51.20%', '0', '-' ) {
		like(
			$html,
			qr{<div\ class="locus_explorer_metric_value">\Q$expected\E</div>}x,
			"Metric value $expected rendered"
		);
	}
	like( $html, qr/&lt;Label&gt;/x, 'Metric label escaped' );
	like( $html, qr/&lt;Value&gt;/x, 'Metric value escaped' );
	is( $metrics->[0]->[1], 100000,    'Original integer unchanged' );
	is( $metrics->[1]->[1], '1234.50', 'Original decimal unchanged' );
};
subtest 'Acquisition dashboard formats large counts' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $dataset = {
		selected_isolate_count => 100_000,
		excluded_isolate_count => 1_550,
		counts                 => {
			isolate_count        => 98_450,
			sequence_occurrences => 98_620,
			distinct_sequences   => 1_284
		}
	};
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_isolate_dataset_summary($dataset);
	}
	foreach my $expected ( '100,000', '1,550', '98,450', '98,620', '1,284' ) {
		like(
			$html,
			qr{<div\ class="locus_explorer_metric_value">\Q$expected\E</div>}x,
			"Acquisition count $expected formatted"
		);
	}
	unlike( $html, qr/Occurrences\ from\ tags/x, 'No tag-specific metrics' );
	is( $dataset->{'selected_isolate_count'}, 100_000, 'Dataset remains numerical' );
};
subtest 'Current isolate selection count formatted' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $context = {
		selection => {
			mode        => 'all',
			isolate_ids => [ 1 .. 100_000 ]
		}
	};
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_selection_actions($context);
	}
	like( $html, qr{<strong>100,000</strong>\ current\ isolates\ selected}x, 'Current isolate selection formatted' );
	like( $html, qr/Refresh\ dataset/x,                                      'Refresh action retained' );
	is( $plugin->{'datastore'}->{'isolate_count_queries'} // 0, 0, 'No additional count query for default selection' );
};
subtest 'Custom isolate selection counts formatted' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'datastore'}->{'isolates'} = [ 1 .. 100_000 ];
	my $context = {
		selection => {
			mode        => 'custom',
			isolate_ids => [ 1 .. 1234 ]
		}
	};
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_selection_actions($context);
	}
	like(
		$html,
		qr{<strong>1,234</strong>\ of\ 100,000\ accessible\ isolates\ selected}x,
		'Selected and accessible counts formatted'
	);
	is( $plugin->{'datastore'}->{'isolate_count_queries'}, 1, 'Accessible total queried once' );
};
subtest 'Acquisition waiting panel formats isolate count' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $html   = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		BIGSdb::Plugins::LocusExplorer::_print_alignment_wait( $plugin, 'BIGSdb_12345', 100_000, { acquisition => 1 } );
	}
	like( $html, qr/100,000\ isolates\ selected/x, 'Waiting panel isolate count formatted' );
	like( $html, qr/data-job-id="BIGSdb_12345"/x,  'Job identifier unchanged' );
};
subtest 'Acquired isolate alignment references acquisition resource' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $dataset = make_isolate_dataset();
	$dataset->{'job_id'} = 'BIGSdb_12345';
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' },
		dataset    => $dataset
	};
	my $data = $plugin->_get_alignment_submission_data( $context, $dataset->{'records'} );
	is_deeply( $data->{'input'}, $dataset->{'records'}, 'Original weighted records submitted' );
	ok( !exists $data->{'membership'}, 'Membership not duplicated in alignment job' );
	is( $data->{'dataset_metadata'}->{'dataset_type'}, 'isolate_sequences', 'Dataset type retained' );
};
subtest 'Isolate alignment fingerprint independent of weighting' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $dataset = make_isolate_dataset();
	$dataset->{'job_id'} = 'BIGSdb_12345';
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' },
		dataset    => $dataset,
		weighting  => 'occurrences'
	};
	my $first = $plugin->_get_alignment_digest( $context, $dataset->{'records'} );
	$context->{'weighting'} = 'distinct_sequences';
	is( $plugin->_get_alignment_digest( $context, $dataset->{'records'} ),
		$first, 'Weighting does not change alignment fingerprint' );
	$dataset->{'job_id'} = 'BIGSdb_67890';
	isnt( $plugin->_get_alignment_digest( $context, $dataset->{'records'} ),
		$first, 'New acquisition changes alignment fingerprint' );
};
subtest 'Isolate alignment site statistics selected by weighting' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $job_id  = 'BIGSdb_12345';
	my $records = [
		{ id => 'sequence_1', sequence => 'AAAA', weight => 9 },
		{ id => 'sequence_2', sequence => 'GAAA', weight => 1 }
	];
	my $unique_records = [ map { +{ %$_, weight => 1 } } @$records ];
	my $manager        = $plugin->{'jobManager'};
	$manager->{'data'}->{$job_id}->{'site_stats'} =
	  get_site_stats( $records, { data_type => 'DNA' } );
	$manager->{'data'}->{$job_id}->{'unique_site_stats'} =
	  get_site_stats( $unique_records, { data_type => 'DNA' } );
	my $weighted = $plugin->_get_isolate_alignment_sites( $job_id, 'occurrences' );
	my $unique   = $plugin->_get_isolate_alignment_sites( $job_id, 'distinct_sequences' );
	is( $weighted->[0]->{'sequence_count'}, 10, 'Ten allele occurrences' );
	is( $unique->[0]->{'sequence_count'},   2,  'Two distinct sequences' );
	is_deeply( $weighted->[0]->{'counts'}, { A => 9, G => 1 }, 'Occurrence weighted residue counts' );
	is_deeply( $unique->[0]->{'counts'},   { A => 1, G => 1 }, 'Distinct sequence residue counts' );
};
subtest 'Missing isolate alignment statistics rejected' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $job_id = 'BIGSdb_12345';
	foreach my $value ( undef, [], {} ) {
		$plugin->{'jobManager'}->{'data'}->{$job_id}->{'unique_site_stats'} =
		  $value;
		ok( !$plugin->_get_isolate_alignment_sites( $job_id, 'distinct_sequences' ),
			'Invalid statistics resource rejected' );
	}
};
subtest 'Completed acquisition starts isolate Variation' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	$plugin->{'config'}->{'jobs_db'}    = 'test_jobs';
	$plugin->{'config'}->{'mafft_path'} = '/usr/bin/mafft';
	$plugin->{'cgi'}->param( analysis => 'snp' );
	my $html = q();
	my $submitted;
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_start_alignment = sub {
			my ( $self, $context, $records ) = @_;
			$submitted = {
				context => $context,
				records => $records
			};
			return;
		};
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_completed_acquisition( $job_id, $task );
	}
	ok( $submitted, 'Alignment initiated' );
	is( $submitted->{'context'}->{'dataset'}->{'job_id'}, $job_id, 'Acquisition resource retained' );
	is( $submitted->{'records'}->[0]->{'weight'},         2,       'Original occurrence weight retained' );
	ok( !exists $submitted->{'context'}->{'dataset'}->{'membership'}, 'Membership not decoded' );
};

sub make_acquired_alignment_plugin {
	my ( $plugin, $acquisition_id ) = make_acquisition_plugin('finished');
	my $manager      = $plugin->{'jobManager'};
	my $alignment_id = 'BIGSdb_67890';
	$manager->{'jobs'}->{$alignment_id} = {
		%{ $manager->{'jobs'}->{$acquisition_id} },
		id     => $alignment_id,
		module => 'SequenceAlignment'
	};
	$manager->{'params'}->{$alignment_id} = {
		%{ $manager->{'params'}->{$acquisition_id} },
		acquisition_job_id => $acquisition_id,
		input_digest       => 'test_alignment_digest'
	};
	return ( $plugin, $alignment_id, $acquisition_id );
}
subtest 'Isolate alignment authorised through acquisition' => sub {
	my ( $plugin, $alignment_id ) = make_acquired_alignment_plugin();
	ok( $plugin->_get_authorised_alignment_job($alignment_id), 'Alignment with accessible acquisition accepted' );
	is( $plugin->{'datastore'}->{'visibility_count_queries'}, 1, 'Complete acquisition selection validated' );
};
subtest 'Isolate alignment rejected after acquisition visibility changes' => sub {
	my ( $plugin, $alignment_id ) = make_acquired_alignment_plugin();
	$plugin->{'datastore'}->{'isolates'} = [ 1, 2 ];
	ok( !$plugin->_get_authorised_alignment_job($alignment_id), 'Alignment rejected after loss of isolate access' );
};
subtest 'Isolate alignment rejected when acquisition expires' => sub {
	my ( $plugin, $alignment_id, $acquisition_id ) = make_acquired_alignment_plugin();
	delete $plugin->{'jobManager'}->{'jobs'}->{$acquisition_id};
	ok( !$plugin->_get_authorised_alignment_job($alignment_id), 'Alignment cannot outlive its acquisition resource' );
};
subtest 'Isolate alignment rejected for incompatible acquisition locus' => sub {
	my ( $plugin, $alignment_id, $acquisition_id ) = make_acquired_alignment_plugin();
	$plugin->{'jobManager'}->{'params'}->{$acquisition_id}->{'locus'} =
	  'different_locus';
	ok( !$plugin->_get_authorised_alignment_job($alignment_id), 'Incompatible acquisition rejected' );
};
subtest 'Isolate alignment polling avoids visibility query' => sub {
	my ( $plugin, $alignment_id ) = make_acquired_alignment_plugin();
	ok( $plugin->_get_authorised_alignment_job( $alignment_id, { status_only => 1 } ), 'Status request authorised' );
	is( $plugin->{'datastore'}->{'visibility_count_queries'} // 0,
		0, 'No isolate visibility query during status polling' );
};
subtest 'Weighted isolate variation landscape data' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $records = [
		{ id => 'sequence_1', sequence => 'AAAA', weight => 9 },
		{ id => 'sequence_2', sequence => 'GAAA', weight => 1 }
	];
	my $sites = get_site_stats( $records, { data_type => 'DNA' } );
	my $data  = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type       => 'DNA',
			isolate_dataset => 1,
			weighting       => 'occurrences'
		}
	);
	is( $data->{'dbtype'},    'isolates',    'Isolate database type retained' );
	is( $data->{'data_type'}, 'DNA',         'Nucleotide data type retained' );
	is( $data->{'weighting'}, 'occurrences', 'Occurrence weighting retained' );
	ok( !$data->{'inspection_enabled'}, 'Membership inspection disabled' );
	ok( !exists $data->{'resource'},    'No inspection resource exposed' );
	is( $data->{'sites'}->[0]->{'sequence_count'}, 10, 'Weighted sequence count retained' );
	is_deeply( $data->{'sites'}->[0]->{'counts'}, { A => 9, G => 1 }, 'Weighted residue counts retained' );
	is( $data->{'sites'}->[0]->{'entropy'},   $sites->[0]->{'entropy'},   'Weighted entropy retained' );
	is( $data->{'sites'}->[0]->{'diversity'}, $sites->[0]->{'diversity'}, 'Weighted diversity retained' );
	ok( !exists $data->{'unique_sites'}, 'No protein weighting dataset introduced' );
};
subtest 'Distinct sequence isolate variation landscape' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $sites  = get_site_stats(
		[
			{ id => 'sequence_1', sequence => 'AAAA', weight => 1 },
			{ id => 'sequence_2', sequence => 'GAAA', weight => 1 }
		],
		{ data_type => 'DNA' }
	);
	my $data = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type       => 'DNA',
			isolate_dataset => 1,
			weighting       => 'distinct_sequences'
		}
	);
	is( $data->{'weighting'},                      'distinct_sequences', 'Distinct sequence weighting retained' );
	is( $data->{'sites'}->[0]->{'sequence_count'}, 2,                    'Two equally weighted sequences' );
	is_deeply( $data->{'sites'}->[0]->{'counts'}, { A => 1, G => 1 }, 'Distinct sequence residue counts retained' );
	is( $data->{'sites'}->[0]->{'entropy'}, 1, 'Expected entropy for two equally frequent residues' );
};
subtest 'Isolate variation landscape renders supported controls' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $sites  = get_site_stats(
		[
			{ id => 'sequence_1', sequence => 'AAAA', weight => 9 },
			{ id => 'sequence_2', sequence => 'GAAA', weight => 1 }
		],
		{ data_type => 'DNA' }
	);
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_variation_landscape(
			'test_locus',
			$sites,
			{
				data_type       => 'DNA',
				isolate_dataset => 1,
				weighting       => 'occurrences'
			}
		);
	}
	foreach my $class (
		qw(variation_chart variation_metric variation_window
		variation_map variation_site_stats variation_site_counts
		variation_region_finder variation_region_download)
	  )
	{
		like( $html, qr/\Q$class\E/x, "$class rendered" );
	}
	unlike( $html, qr/variation_sequence_explorer/x, 'Sequence Explorer not rendered without inspection resource' );
	unlike( $html, qr/variation_inspection_copy/x,   'Membership copy control not rendered' );
	unlike(
		$html,
		qr/weighted\ by\ allele\ designation\ occurrences/x,
		'Weighting description not repeated in landscape'
	);
	my ($json) = $html =~ m{<script\ type="application/json"\ class="variation_data">(.*?)</script>}sx;
	ok( defined $json, 'Landscape JSON rendered' );
	my $data = decode_json($json);
	is( $data->{'weighting'}, 'occurrences', 'JSON weighting retained' );
	ok( !$data->{'inspection_enabled'}, 'JSON inspection disabled' );
	ok( !exists $data->{'resource'},    'No inspection resource in JSON' );
};
subtest 'Peptide isolate variation landscape' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $sites  = get_site_stats(
		[
			{ id => 'sequence_1', sequence => 'MKA', weight => 9 },
			{ id => 'sequence_2', sequence => 'MK*', weight => 1 }
		],
		{ data_type => 'peptide' }
	);
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_variation_landscape(
			'test_locus',
			$sites,
			{
				data_type       => 'peptide',
				isolate_dataset => 1,
				weighting       => 'occurrences'
			}
		);
	}
	like( $html, qr/value="stop_proportion"/x, 'Stop proportion metric available' );
	like( $html, qr/variation_region_finder/x, 'Peptide region finder available' );
	unlike(
		$html,
		qr/variation_sequence_explorer/x,
		'Peptide Sequence Explorer not rendered without inspection resource'
	);
};
subtest 'Sequence definition landscape retains inspection resource' => sub {
	my $plugin = make_plugin();
	my $sites  = get_site_stats( [ { id => '1', sequence => 'AAAA' }, { id => '2', sequence => 'GAAA' } ],
		{ data_type => 'DNA' } );
	my $data = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type => 'DNA',
			job_id    => 'BIGSdb_12345'
		}
	);
	is( $data->{'resource'}->{'job_id'}, 'BIGSdb_12345', 'Existing inspection resource retained' );
	ok( !exists $data->{'inspection_enabled'}, 'No new inspection restriction for sequence definitions' );
	is( $data->{'weighting'}, 'allele_definitions',
		'Sequence definition landscape defaults to allele definition weighting' );
};
subtest 'Completed isolate alignment renders interactive Variation' => sub {
	my ( $plugin, $alignment_id ) = make_acquired_alignment_plugin();
	$plugin->{'config'}->{'tmp_dir'} = tempdir( CLEANUP => 1 );
	my $manager = $plugin->{'jobManager'};
	my $records = [
		{ id => 'sequence_1', sequence => 'AAAA', weight => 9 },
		{ id => 'sequence_2', sequence => 'GAAA', weight => 1 }
	];
	$manager->{'data'}->{$alignment_id}->{'site_stats'} =
	  get_site_stats( $records, { data_type => 'DNA' } );
	$manager->{'data'}->{$alignment_id}->{'unique_site_stats'} =
	  get_site_stats( [ map { +{ %$_, weight => 1 } } @$records ], { data_type => 'DNA' } );
	my $task = $plugin->_get_authorised_alignment_job($alignment_id);
	ok( $task, 'Alignment authorised' );

	foreach my $weighting (qw(occurrences distinct_sequences)) {
		$plugin->{'cgi'}->param( weighting => $weighting );
		my $html = q();
		my $success;
		{
			no warnings 'redefine';
			local *MockAsyncJobManager::get_job_data = sub {
				my ( $self, $id, $key ) = @_;
				die "Unexpected resource decoding: $key"
				  if $key eq 'membership' || $key eq 'alignment';
				return $self->{'data'}->{$id}->{$key};
			};
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$success = $plugin->_print_completed_isolate_alignment( $alignment_id, $task );
		}
		ok( $success, "Variation rendered for $weighting" );
		like( $html, qr/locus_variation_landscape/x,           "Interactive landscape rendered for $weighting" );
		like( $html, qr/Detailed\ residue\ frequency\ table/x, "Detailed frequency table rendered for $weighting" );
		like( $html, qr/Residue\ frequencies\ \(/x,            "Frequency download available for $weighting" );
		my $sections = () = $html =~ /id="resultsfooter"/gx;
		is( $sections, 1, 'Single Downloads section' );
		unlike( $html, qr/isolate_variation_entropy/x, 'Interim chart no longer rendered' );
		my ($json) = $html =~ m{<script\ type="application/json"\ class="variation_data">(.*?)</script>}sx;
		my $data = decode_json($json);
		is( $data->{'weighting'}, $weighting, 'Correct weighting transmitted' );
		is(
			$data->{'sites'}->[0]->{'sequence_count'},
			$weighting eq 'occurrences' ? 10 : 2,
			'Correct weighted site statistics transmitted'
		);
	}
};
subtest 'Distinct protein weighting restricted to Translation' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'cgi'}->param( weighting => 'distinct_proteins' );
	is( $plugin->_get_isolate_weighting, 'occurrences', 'Protein weighting not available for nucleotide analysis' );
	is( $plugin->_get_isolate_weighting( { translation => 1 } ),
		'distinct_proteins', 'Protein weighting available for Translation' );
	$plugin->{'cgi'}->param( weighting => 'distinct_sequences' );
	is( $plugin->_get_isolate_weighting( { translation => 1 } ),
		'distinct_sequences', 'Distinct nucleotide sequence weighting available' );
};

sub make_weighted_protein_groups {
	return [
		{
			id         => 'protein_1',
			sequence   => 'MKA',
			weight     => 9,
			allele_ids => [qw(sequence_1 sequence_2)]
		},
		{
			id         => 'protein_2',
			sequence   => 'MKGAA',
			weight     => 1,
			allele_ids => ['sequence_3']
		},
		{
			id         => 'protein_3',
			sequence   => q(),
			weight     => 2,
			allele_ids => ['sequence_4']
		}
	];
}
subtest 'Three protein weighting modes' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $groups   = make_weighted_protein_groups();
	my %expected = (
		occurrences        => [ 9, 1 ],
		distinct_sequences => [ 2, 1 ],
		distinct_proteins  => [ 1, 1 ]
	);
	foreach my $weighting ( sort keys %expected ) {
		my $records = $plugin->_get_weighted_protein_records( $groups, $weighting );
		is_deeply( [ map { $_->{'weight'} } @$records ], $expected{$weighting}, "Correct weights for $weighting" );
		is( scalar @$records, 2, 'Empty protein excluded' );
	}
	is_deeply( [ map { $_->{'weight'} } @$groups ], [ 9, 1, 2 ], 'Original protein groups unchanged' );
};
subtest 'Weighted protein length statistics' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $groups   = make_weighted_protein_groups();
	my %expected = (
		occurrences        => [ 10, 3.2 ],
		distinct_sequences => [ 3,  11 / 3 ],
		distinct_proteins  => [ 2,  4 ]
	);
	foreach my $weighting ( sort keys %expected ) {
		my $records = $plugin->_get_weighted_protein_records( $groups, $weighting );
		my $stats   = BIGSdb::SequenceAnalysis::get_sequence_stats( $records, { data_type => 'peptide' } );
		is( $stats->{'sequence_count'}, $expected{$weighting}->[0], "Weighted protein count for $weighting" );
		cmp_ok( abs( $stats->{'mean_length'} - $expected{$weighting}->[1] ),
			'<', 1e-10, "Weighted mean protein length for $weighting" );
	}
};
subtest 'Isolate translation selects correct statistics resource' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $job_id  = 'BIGSdb_12345';
	my $manager = $plugin->{'jobManager'};
	$manager->{'data'}->{$job_id} = {
		summary        => {},
		protein_groups => make_weighted_protein_groups(),
		metadata       => {
			operation    => 'translate',
			dataset_type => 'isolate_sequences'
		},
		site_stats          => [ { sequence_count => 10 } ],
		sequence_site_stats => [ { sequence_count => 3 } ],
		unique_site_stats   => [ { sequence_count => 2 } ]
	};
	my %expected = (
		occurrences        => 10,
		distinct_sequences => 3,
		distinct_proteins  => 2
	);
	foreach my $weighting ( sort keys %expected ) {
		my $resources = $plugin->_get_isolate_translation_resources( $job_id, $weighting );
		ok( $resources, "Resources loaded for $weighting" );
		is( $resources->{'sites'}->[0]->{'sequence_count'},
			$expected{$weighting}, "Correct site statistics for $weighting" );
	}
};
subtest 'Empty protein variation resource is valid' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $job_id = 'BIGSdb_12345';
	$plugin->{'jobManager'}->{'data'}->{$job_id} = {
		summary        => {},
		protein_groups => [],
		metadata       => {
			operation    => 'translate',
			dataset_type => 'isolate_sequences'
		},
		site_stats => []
	};
	my $resources = $plugin->_get_isolate_translation_resources( $job_id, 'occurrences' );
	ok( $resources, 'Empty translation results accepted' );
	is_deeply( $resources->{'sites'}, [], 'Empty statistics retained' );
};
subtest 'Missing selected translation statistics rejected' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $job_id = 'BIGSdb_12345';
	$plugin->{'jobManager'}->{'data'}->{$job_id} = {
		summary        => {},
		protein_groups => [],
		metadata       => {
			operation    => 'translate',
			dataset_type => 'isolate_sequences'
		},
		site_stats => []
	};
	ok( !$plugin->_get_isolate_translation_resources( $job_id, 'distinct_proteins' ),
		'Missing distinct protein statistics rejected' );
};
subtest 'Isolate translation avoids alignment and membership decoding' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $job_id = 'BIGSdb_12345';
	$plugin->{'jobManager'}->{'data'}->{$job_id} = {
		summary        => {},
		protein_groups => make_weighted_protein_groups(),
		metadata       => {
			operation    => 'translate',
			dataset_type => 'isolate_sequences'
		},
		unique_site_stats => []
	};
	{
		no warnings 'redefine';
		local *MockAsyncJobManager::get_job_data = sub {
			my ( $self, $id, $key ) = @_;
			die "Unexpected resource decoding: $key"
			  if $key eq 'alignment'
			  || $key eq 'membership'
			  || $key eq 'translation_stats'
			  || $key eq 'site_stats'
			  || $key eq 'sequence_site_stats';
			return $self->{'data'}->{$id}->{$key};
		};
		ok( $plugin->_get_isolate_translation_resources( $job_id, 'distinct_proteins' ),
			'Only required translation resources decoded' );
	}
};
subtest 'Distinct protein isolate landscape contract' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $sites  = get_site_stats(
		[
			{ id => 'protein_1', sequence => 'MKA', weight => 1 }, { id => 'protein_2', sequence => 'MKG', weight => 1 }
		],
		{ data_type => 'peptide' }
	);
	my $data = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type       => 'peptide',
			isolate_dataset => 1,
			translation     => 1,
			operation       => 'translate',
			weighting       => 'distinct_proteins'
		}
	);
	is( $data->{'operation'},                      'translate',         'Translation operation retained' );
	is( $data->{'weighting'},                      'distinct_proteins', 'Protein weighting retained' );
	is( $data->{'data_type'},                      'peptide',           'Protein data type retained' );
	is( $data->{'sites'}->[0]->{'sequence_count'}, 2,                   'Two distinct proteins' );
	ok( !$data->{'inspection_enabled'}, 'Membership inspection disabled' );
	ok( !exists $data->{'resource'},    'No inspection resource exposed' );
};
subtest 'Isolate translation uses configured genetic code and locus ORF' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $dataset = make_isolate_dataset();
	$dataset->{'job_id'} = 'BIGSdb_12345';
	$plugin->{'system'}->{'codon_table'} = 4;
	my $context = {
		locus      => 'test_locus',
		locus_info => {
			data_type => 'DNA',
			orf       => 2
		},
		dataset => $dataset
	};
	my $submitted;
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_start_alignment = sub {
			my ( $self, $submitted_context, $records, $options ) = @_;
			$submitted = {
				context => $submitted_context,
				records => $records,
				options => $options
			};
			return;
		};
		$plugin->_start_isolate_translation($context);
	}
	ok( $submitted, 'Translation submitted' );
	is( $submitted->{'options'}->{'operation'},         'translate', 'Translation operation' );
	is( $submitted->{'options'}->{'orf'},               2,           'Locus ORF retained' );
	is( $submitted->{'options'}->{'translation_table'}, 4,           'Configured genetic code retained' );
	is_deeply( $submitted->{'records'},
		$dataset->{'records'}, 'Original occurrence-weighted nucleotide records submitted' );
};
subtest 'Isolate translation fingerprint independent of weighting' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $dataset = make_isolate_dataset();
	$dataset->{'job_id'} = 'BIGSdb_12345';
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' },
		dataset    => $dataset
	};
	my $options = {
		operation         => 'translate',
		orf               => 1,
		translation_table => 11
	};
	my $first = $plugin->_get_alignment_digest( $context, $dataset->{'records'}, $options );
	foreach my $weighting (qw(occurrences distinct_sequences distinct_proteins)) {
		$plugin->{'cgi'}->param( weighting => $weighting );
		is( $plugin->_get_alignment_digest( $context, $dataset->{'records'}, $options ),
			$first, "Translation fingerprint unchanged for $weighting" );
	}
	$options->{'translation_table'} = 4;
	isnt( $plugin->_get_alignment_digest( $context, $dataset->{'records'}, $options ),
		$first, 'Genetic code changes translation fingerprint' );
};
subtest 'Isolate Codon usage availability' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'config'}->{'jobs_db'} = 'test_jobs';
	delete $plugin->{'config'}->{'emboss_path'};
	my @cases = ( [ 'DNA', 1, 1 ], [ 'DNA', 0, 0 ], [ 'peptide', 1, 0 ] );
	foreach my $case (@cases) {
		my ( $data_type, $coding, $expected ) = @$case;
		my $analyses = $plugin->_get_available_isolate_analyses(
			{
				locus_info => {
					data_type       => $data_type,
					coding_sequence => $coding
				}
			}
		);
		my $available =
		  grep { $_ eq 'codon' } @$analyses;
		is( $available, $expected, "Codon usage availability for $data_type, coding=$coding" );
	}
};
subtest 'Isolate Codon usage summary formatting' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $stats  = BIGSdb::SequenceAnalysis::get_codon_usage( [ { sequence => 'GCAGCA', weight => 100_000 } ] );
	my $html   = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_codon_summary( 'test_locus', $stats, 'occurrences' );
	}
	like( $html, qr/codon_summary/x,       'Summary rendered' );
	like( $html, qr/100,000/x,             'Occurrence count formatted' );
	like( $html, qr/200,000/x,             'Codon count formatted' );
	like( $html, qr/Allele\ occurrences/x, 'Weighting identified' );
	like( $html, qr/genetic\ code:\ 11/x,  'Default genetic code displayed' );
};
subtest 'Weighted isolate Codon usage chart data' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $stats  = BIGSdb::SequenceAnalysis::get_codon_usage(
		[ { sequence => 'GCA', weight => 3 }, { sequence => 'AAT', weight => 1 } ] );
	my $charts = $plugin->_get_codon_chart_data($stats);
	my %charts = map { $_->{'id'} => $_ } @$charts;
	is( scalar @$charts, 3, 'Three codon usage charts' );
	is_deeply(
		$charts{'locus_codon_gc_chart'}->{'data'},
		[ { label => 'GC1', value => 75 }, { label => 'GC2', value => 75 }, { label => 'GC3', value => 0 } ],
		'Weighted positional GC chart'
	);
	my %composition = map { $_->{'label'} => $_->{'value'} } @{ $charts{'locus_codon_amino_acid_chart'}->{'data'} };
	is( $composition{'A'}, 75, 'Weighted alanine composition' );
	is( $composition{'N'}, 25, 'Weighted asparagine composition' );
	my %rscu = map { $_->{'label'} => $_->{'value'} } @{ $charts{'locus_codon_rscu_chart'}->{'data'} };
	is( $rscu{'GCA (A)'}, 4, 'Alanine RSCU retained' );
	is( $rscu{'GCC (A)'}, 0, 'Unused synonymous codon retained' );
	ok( !exists $rscu{'TTT (F)'},                                 'Absent amino acid excluded' );
	ok( !$charts{'locus_codon_gc_chart'}->{'property_colouring'}, 'GC chart does not support amino acid colouring' );

	foreach my $id (qw(locus_codon_amino_acid_chart locus_codon_rscu_chart)) {
		ok( $charts{$id}->{'property_colouring'}, "$id supports amino acid colouring" );
		foreach my $datum ( @{ $charts{$id}->{'data'} } ) {
			like( $datum->{'amino_acid'}, qr/\A[ACDEFGHIKLMNPQRSTVWY*]\z/x, 'Amino acid identity supplied' );
		}
	}
};
subtest 'Codon usage downloads preserve numerical values' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $stats  = BIGSdb::SequenceAnalysis::get_codon_usage( [ { sequence => 'AAAGCT', weight => 10_000 } ] );
	my $rows   = $plugin->_get_codon_rows($stats);
	is( scalar @$rows, 65, 'Header and all 64 codons' );
	my ($aaa) = grep { $_->[0] eq 'AAA' } @$rows;
	is( $aaa->[5], 10_000, 'Count remains numerical' );
	is( $aaa->[2], 1,      'Synonymous fraction retained' );
	is( $aaa->[3], 500,    'Frequency retained' );
	is( $aaa->[4], 2,      'RSCU retained' );
	my $summary = $plugin->_get_codon_summary_rows( $stats, 'occurrences' );
	my %summary = map { $_->[0] => $_->[1] } @$summary;
	is( $summary{'Weighting'},         'occurrences', 'Weighting exported' );
	is( $summary{'valid_codon_count'}, 20_000,        'Unformatted count exported' );
	is( $summary{'translation_table'}, 11,            'Genetic code exported' );
};
subtest 'Completed acquisition dispatches Codon usage' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	$plugin->{'config'}->{'jobs_db'} = 'test_jobs';
	$plugin->{'cgi'}->param( analysis => 'codon' );
	my $task = $plugin->_get_authorised_acquisition_job($job_id);
	my $called;
	my $html = q();
	{
		no warnings 'redefine';
		local *MockAsyncDatastore::get_locus_info = sub {
			return {
				data_type       => 'DNA',
				coding_sequence => 1,
				orf             => 2
			};
		};
		local *BIGSdb::Plugins::LocusExplorer::_print_isolate_codon_usage = sub {
			my ( $self, $dataset, $locus_info ) = @_;
			$called = {
				dataset    => $dataset,
				locus_info => $locus_info
			};
			return;
		};
		local *BIGSdb::Plugins::LocusExplorer::_start_alignment = sub {
			die 'Codon usage must not submit an alignment';
		};
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_completed_acquisition( $job_id, $task );
	}
	ok( $called, 'Codon usage dispatched' );
	is( $called->{'dataset'}->{'job_id'}, $job_id, 'Acquired dataset reused' );
	is( $called->{'locus_info'}->{'orf'}, 2,       'Locus reading frame retained' );
	ok( !exists $called->{'dataset'}->{'membership'}, 'Membership not decoded' );
};
subtest 'Isolate Codon usage reuses acquisition across weighting modes' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $manager = $plugin->{'jobManager'};
	$manager->{'reusable_jobs'} = [$job_id];
	$plugin->{'config'}->{'jobs_db'} = 'test_jobs';
	$plugin->{'cgi'}->param( analysis => 'codon' );
	foreach my $weighting (qw(occurrences distinct_sequences)) {
		$plugin->{'cgi'}->param( weighting => $weighting );
		my $html = q();
		{
			no warnings 'redefine';
			local *MockAsyncDatastore::get_locus_info = sub {
				return {
					data_type       => 'DNA',
					coding_sequence => 1,
					orf             => 1
				};
			};
			local *BIGSdb::Plugins::LocusExplorer::_print_codon_downloads = sub {
				return;
			};
			local *BIGSdb::Plugins::LocusExplorer::_start_alignment = sub {
				die 'Unexpected alignment submission';
			};
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->_start_acquisition( make_acquisition_context() );
		}
		like( $html, qr/codon_summary/x, "Codon usage rendered for $weighting" );
		is( $manager->{'add_job_calls'} // 0, 0, "No new job for $weighting" );
	}
};
subtest 'Completed acquisition analytical dispatch' => sub {
	foreach my $analysis (qw(overview snp codon translate)) {
		my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
		$plugin->{'config'}->{'jobs_db'}    = 'test_jobs';
		$plugin->{'config'}->{'mafft_path'} = '/usr/bin/mafft';
		$plugin->{'cgi'}->param( analysis => $analysis );
		my $task = $plugin->_get_authorised_acquisition_job($job_id);
		my @called;
		my $html = q();
		my $success;
		{
			no warnings 'redefine';
			local *MockAsyncDatastore::get_locus_info = sub {
				return {
					data_type       => 'DNA',
					coding_sequence => 1,
					orf             => 1
				};
			};
			local *BIGSdb::Plugins::LocusExplorer::_print_isolate_overview = sub {
				push @called, 'overview';
				return;
			};
			local *BIGSdb::Plugins::LocusExplorer::_start_alignment = sub {
				push @called, 'snp';
				return;
			};
			local *BIGSdb::Plugins::LocusExplorer::_print_isolate_codon_usage = sub {
				push @called, 'codon';
				return;
			};
			local *BIGSdb::Plugins::LocusExplorer::_start_isolate_translation = sub {
				push @called, 'translate';
				return;
			};
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$success = $plugin->_print_completed_acquisition( $job_id, $task );
		}
		ok( $success, "Acquisition handled for $analysis" );
		is_deeply( \@called, [$analysis], "Only $analysis dispatched" );
	}
};
subtest 'Codon chart colouring respects genetic code' => sub {
	my $plugin = make_versioned_isolate_plugin();
	foreach my $table ( 11, 4 ) {
		my $stats =
		  BIGSdb::SequenceAnalysis::get_codon_usage( [ { sequence => 'TGATGG' } ], { translation_table => $table } );
		my $charts = $plugin->_get_codon_chart_data($stats);
		my ($rscu) = grep { $_->{'id'} eq 'locus_codon_rscu_chart' } @$charts;
		my ($tga)  = grep { $_->{'label'} =~ /\ATGA\s/x } @{ $rscu->{'data'} };
		ok( $tga, "TGA present under genetic code $table" );
		is( $tga->{'amino_acid'}, $table == 11 ? '*' : 'W', "Correct amino acid colour identity under code $table" );
	}
};
subtest 'Codon property chart JavaScript generation' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $stats  = BIGSdb::SequenceAnalysis::get_codon_usage( [ { sequence => 'AAAGCT' } ] );
	my $charts = $plugin->_get_codon_chart_data($stats);
	foreach my $chart (@$charts) {
		my $javascript = $plugin->_get_overview_chart_javascript($chart);
		if ( $chart->{'property_colouring'} ) {
			like( $javascript, qr/\ABIGSdbLocusExplorer\.generatePropertyChart\(/x, 'Property chart wrapper used' );
		} else {
			like( $javascript, qr/\ABIGSdbLocusExplorer\.generateChart\(/x, 'Branded chart generator used' );
		}
	}
};
subtest 'Codon charts render shared colouring controls' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $stats  = BIGSdb::SequenceAnalysis::get_codon_usage( [ { sequence => 'AAAGCT' } ] );
	my $charts = $plugin->_get_codon_chart_data($stats);
	my $html   = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_overview_charts($charts);
	}
	my @selectors = $html =~ /id="le_codon_colouring"/gx;
	is( scalar @selectors, 1, 'Single shared colouring selector' );
	like( $html, qr/value="uniform"/x,        'Uniform colour option' );
	like( $html, qr/value="properties"/x,     'Amino acid property option' );
	like( $html, qr/le_codon_colour_legend/x, 'Property legend rendered' );
};
subtest 'Codon table uses standard query result styling' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $stats  = BIGSdb::SequenceAnalysis::get_codon_usage( [ { sequence => 'AAAGCT', weight => 10_000 } ] );
	my $html   = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_codon_table($stats);
	}
	like( $html, qr/<table\ class="resultstable\ tablesorter">/x, 'Standard result table spacing and sorting' );
	my @rows = $html =~ /<tr><td>/gx;
	is( scalar @rows, 64, 'All codon rows rendered' );
	unlike( $html, qr/<tr\ class="td[12]">/x, 'No static row classes interfering with tablesorter' );
	like( $html, qr/<td>10,000<\/td>/x, 'Large codon count remains formatted' );
};
subtest 'Peptide composition supports amino acid property colouring' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $records =
	  [ { id => 'protein_1', sequence => 'MKA', weight => 9 }, { id => 'protein_2', sequence => 'MKGA', weight => 1 } ];
	my $stats   = BIGSdb::SequenceAnalysis::get_sequence_stats( $records, { data_type => 'peptide' } );
	my $context = {
		locus       => 'test_locus',
		locus_info  => { data_type => 'peptide' },
		dataset     => 1,
		weighting   => 'occurrences',
		translation => 1
	};
	my $charts      = $plugin->_get_overview_chart_data( $context, $records, $stats );
	my %charts      = map { $_->{'id'} => $_ } @$charts;
	my $composition = $charts{'locus_composition_chart'};
	ok( $composition->{'property_colouring'}, 'Peptide composition supports property colouring' );

	foreach my $datum ( @{ $composition->{'data'} } ) {
		is( $datum->{'amino_acid'}, $datum->{'label'}, 'Amino acid identity retained' );
	}
	ok( !$charts{'locus_length_chart'}->{'property_colouring'}, 'Length distribution unaffected' );
	like(
		$plugin->_get_overview_chart_javascript($composition),
		qr/\ABIGSdbLocusExplorer\.generatePropertyChart\(/x,
		'Property chart generator used'
	);
};
subtest 'Nucleotide composition retains standard colouring' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $records = [ { id => 'sequence_1', sequence => 'ATGC', weight => 10 } ];
	my $stats   = BIGSdb::SequenceAnalysis::get_sequence_stats( $records, { data_type => 'DNA' } );
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' },
		dataset    => 1,
		weighting  => 'occurrences'
	};
	my $charts = $plugin->_get_overview_chart_data( $context, $records, $stats );
	my ($composition) = grep { $_->{'id'} eq 'locus_composition_chart' } @$charts;
	ok( !$composition->{'property_colouring'}, 'Nucleotide composition retains uniform colouring' );
	foreach my $datum ( @{ $composition->{'data'} } ) {
		ok( !exists $datum->{'amino_acid'}, 'No amino acid metadata for nucleotide residues' );
	}
	like(
		$plugin->_get_overview_chart_javascript($composition),
		qr/\ABIGSdbLocusExplorer\.generateChart\(/x,
		'Branded chart generator used'
	);
};
subtest 'Locus Explorer declares plugin stylesheet' => sub {
	my $plugin = make_plugin();
	my $values = $plugin->get_initiation_values;
	is( $values->{'pluginCSS'}, 'LocusExplorer.min.css', 'Plugin stylesheet declared' );
	is( $values->{'pluginJS'},  'LocusExplorer.min.js',  'Plugin JavaScript retained' );
	ok( $values->{'billboard'}, 'Chart dependency retained' );
	ok( $values->{'select2'},   'Select2 dependency retained' );
};
subtest 'Locus Explorer AJAX responses do not load stylesheet' => sub {
	my $plugin = make_plugin();
	foreach my $function (qw(analysisStatus analysisResults)) {
		$plugin->{'cgi'}->param( function => $function );
		my $values = $plugin->get_initiation_values;
		ok( !exists $values->{'pluginCSS'}, "No stylesheet declaration for $function" );
	}
};

sub make_isolate_inspection_resource {
	return {
		dataset_type       => 'isolate_sequences',
		operation          => 'align',
		data_type          => 'DNA',
		locus              => 'test_locus',
		job_id             => 'BIGSdb_67890',
		acquisition_job_id => 'BIGSdb_12345',
		records            => [
			{ id => 'sequence_1', sequence => 'AAAA', weight => 3 },
			{ id => 'sequence_2', sequence => 'AGAA', weight => 2 },
			{ id => 'sequence_3', sequence => 'GAAA', weight => 1 }
		]
	};
}

sub make_isolate_inspection_membership {
	return {
		sequence_1 => [
			{ isolate_id => 1, allele_id => '1' },
			{ isolate_id => 2, allele_id => '1' },
			{ isolate_id => 3, allele_id => '2' }
		],
		sequence_2 => [ { isolate_id => 1, allele_id => '3' }, { isolate_id => 4, allele_id => '3' } ],
		sequence_3 => [ { isolate_id => 5, allele_id => '4' } ]
	};
}
subtest 'Matching isolate membership deduplicates identifiers' => sub {
	my $plugin     = make_versioned_isolate_plugin();
	my $resource   = make_isolate_inspection_resource();
	my $membership = make_isolate_inspection_membership();
	my $matching   = $plugin->_get_records_at_site( $resource->{'records'}, { position => 1, residue => 'A' } );
	my $members    = $plugin->_get_matching_isolate_membership( $matching, $membership );
	is_deeply( $members->{'isolate_ids'}, [ 1, 2, 3, 4 ], 'Isolate with multiple matching designations counted once' );
	is_deeply( $members->{'allele_ids'}, [ '1', '2', '3' ], 'Distinct allele identifiers retained' );
	is( $members->{'occurrence_count'}, 5, 'Five allele occurrences' );
	is( $members->{'sequence_count'},   2, 'Two distinct sequences' );
};
subtest 'Isolate site membership pagination' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( pos             => 1 );
	$q->param( residue         => 'A' );
	$q->param( membership_type => 'isolates' );
	$q->param( limit           => 2 );
	$q->param( offset          => 0 );
	my $first = $plugin->_get_isolate_site_members($resource);
	is( $first->{'status'},           'ok', 'Membership retrieved' );
	is( $first->{'total'},            4,    'Four matching isolates' );
	is( $first->{'isolate_count'},    4,    'Isolate count retained' );
	is( $first->{'allele_count'},     3,    'Distinct allele count retained' );
	is( $first->{'occurrence_count'}, 5,    'Occurrence count retained' );
	is( $first->{'sequence_count'},   2,    'Distinct sequence count retained' );
	is_deeply( $first->{'ids'}, [ 1, 2 ], 'First isolate page' );
	$q->param( offset => 2 );
	my $second = $plugin->_get_isolate_site_members($resource);
	is_deeply( $second->{'ids'}, [ 3, 4 ], 'Second isolate page' );
	is( $second->{'total'}, 4, 'Total unchanged during pagination' );
	$q->param( offset => 4 );
	my $empty = $plugin->_get_isolate_site_members($resource);
	is_deeply( $empty->{'ids'}, [], 'Offset beyond final page handled' );
};
subtest 'Isolate site allele membership pagination' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( pos             => 1 );
	$q->param( residue         => 'A' );
	$q->param( membership_type => 'alleles' );
	$q->param( limit           => 2 );
	$q->param( offset          => 0 );
	my $first = $plugin->_get_isolate_site_members($resource);
	is( $first->{'membership_type'}, 'alleles', 'Allele display selected' );
	is( $first->{'total'},           3,         'Three distinct matching alleles' );
	is_deeply( $first->{'ids'}, [ '1', '2' ], 'First allele page' );
	$q->param( offset => 2 );
	my $second = $plugin->_get_isolate_site_members($resource);
	is_deeply( $second->{'ids'}, ['3'], 'Final allele page' );
	is( $second->{'isolate_count'}, 4, 'Isolate count remains available' );
};
subtest 'Isolate membership independent of analytical weighting' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( pos       => 1 );
	$q->param( residue   => 'A' );
	$q->param( weighting => 'occurrences' );
	my $weighted = $plugin->_get_isolate_site_members($resource);
	$q->param( weighting => 'distinct_sequences' );
	my $distinct = $plugin->_get_isolate_site_members($resource);
	is_deeply( $distinct, $weighted, 'Membership unchanged by statistical weighting' );
};
subtest 'Invalid isolate membership resource rejected' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'cgi'}->param( pos     => 1 );
	$plugin->{'cgi'}->param( residue => 'A' );
	my $data = $plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'} = {};
	ok( !$plugin->_get_isolate_site_members($resource), 'Missing membership rejected' );
	$data->{'membership'} = make_isolate_inspection_membership();
	delete $data->{'membership'}->{'sequence_1'};
	ok( !$plugin->_get_isolate_site_members($resource), 'Missing sequence membership rejected' );
	$data->{'membership'} = make_isolate_inspection_membership();
	pop @{ $data->{'membership'}->{'sequence_1'} };
	ok( !$plugin->_get_isolate_site_members($resource), 'Membership inconsistent with occurrence weight rejected' );
	$data->{'membership'} = make_isolate_inspection_membership();
	delete $data->{'membership'}->{'sequence_1'}->[0]->{'isolate_id'};
	ok( !$plugin->_get_isolate_site_members($resource), 'Missing isolate provenance rejected' );
};
subtest 'Isolate residue without matching sequences' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	$plugin->{'cgi'}->param( pos     => 1 );
	$plugin->{'cgi'}->param( residue => 'T' );
	my $result = $plugin->_get_isolate_site_members($resource);
	is( $result->{'status'},           'ok', 'Empty membership is valid' );
	is( $result->{'total'},            0,    'No matching isolates' );
	is( $result->{'occurrence_count'}, 0,    'No matching occurrences' );
	is_deeply( $result->{'ids'}, [], 'Empty identifier list' );
};
subtest 'Invalid isolate membership parameters rejected' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q     = $plugin->{'cgi'};
	my @cases = (
		{ pos             => 0 },
		{ pos             => 5 },
		{ residue         => 'AA' },
		{ offset          => -1 },
		{ limit           => 0 },
		{ membership_type => 'invalid' }
	);
	foreach my $case (@cases) {
		$q->param( pos             => 1 );
		$q->param( residue         => 'A' );
		$q->param( offset          => 0 );
		$q->param( limit           => 50 );
		$q->param( membership_type => 'isolates' );
		foreach my $key ( keys %$case ) {
			$q->param( $key => $case->{$key} );
		}
		ok( !$plugin->_get_isolate_site_members($resource), 'Invalid membership request rejected' );
	}
};
subtest 'Unsupported isolate inspection operations rejected' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	foreach my $function (qw(proteinMembers siteProfiles siteProfileMembers matchingAlleles)) {
		my $json = q();
		{
			no warnings 'redefine';
			local *BIGSdb::Plugins::LocusExplorer::_get_inspection_resource = sub {
				return $resource;
			};
			open( my $fh, '>', \$json ) or die $!;
			local *STDOUT = $fh;
			$plugin->_sequence_inspection($function);
		}
		my $response = decode_json($json);
		is( $response->{'status'}, 'unavailable', "$function remains unavailable for isolate datasets" );
	}
};
subtest 'Isolate Variation exposes authorised inspection resource' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $sites  = get_site_stats(
		[
			{ id => 'sequence_1', sequence => 'AAAA', weight => 9 },
			{ id => 'sequence_2', sequence => 'GAAA', weight => 1 }
		],
		{ data_type => 'DNA' }
	);
	my $data = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type       => 'DNA',
			isolate_dataset => 1,
			weighting       => 'occurrences',
			job_id          => 'BIGSdb_67890'
		}
	);
	ok( $data->{'inspection_enabled'}, 'Inspection enabled' );
	is( $data->{'resource'}->{'job_id'},       'BIGSdb_67890',      'Alignment resource exposed' );
	is( $data->{'resource'}->{'dataset_type'}, 'isolate_sequences', 'Isolate dataset identified' );
	ok( !exists $data->{'resource'}->{'acquisition_job_id'}, 'Acquisition resource resolved server-side' );
};
subtest 'Isolate membership panel exposes only supported controls' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $html   = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_isolate_membership_panel;
	}
	like( $html, qr/variation_site_inspection/x,       'Inspection panel rendered' );
	like( $html, qr/variation_membership_type/x,       'Membership selector rendered' );
	like( $html, qr/value="isolates"/x,                'Isolate display option' );
	like( $html, qr/value="alleles"/x,                 'Allele display option' );
	like( $html, qr/variation_inspection_navigation/x, 'Pagination available' );
	like( $html, qr/variation_inspection_copy/x,       'Displayed ID copy available' );
	like( $html, qr/variation_copy_all_members/x,      'Complete membership copying available' );
	like( $html, qr/variation_inspection_sequences/x,  'View matching sequences action available' );
	like( $html, qr/variation_analyse_isolates/x,      'Isolate subset analysis action available' );
	like(
		$html,
		qr/Subset\ analysis\ includes\ all\ eligible\ allele\ designations/x,
		'Subset acquisition semantics explained'
	);

	foreach
	  my $class (qw(variation_copy_all variation_analyse_alleles variation_inspection_profiles variation_site_link))
	{
		unlike( $html, qr/class="[^"]*\b\Q$class\E\b[^"]*"/x, "$class not rendered" );
	}
};

sub make_isolate_translation_inspection_resource {
	my $resource = make_isolate_inspection_resource();
	$resource->{'operation'} = 'translate';
	$resource->{'data_type'} = 'peptide';
	$resource->{'records'}   = [
		{
			id         => 'protein_1',
			sequence   => 'MKA',
			weight     => 5,
			allele_ids => [qw(sequence_1 sequence_2)]
		},
		{
			id         => 'protein_2',
			sequence   => 'MGA',
			weight     => 1,
			allele_ids => ['sequence_3']
		}
	];
	return $resource;
}
subtest 'Translated isolate membership resolves nucleotide provenance' => sub {
	my $plugin     = make_versioned_isolate_plugin();
	my $resource   = make_isolate_translation_inspection_resource();
	my $membership = make_isolate_inspection_membership();
	my $matching   = $plugin->_get_records_at_site( $resource->{'records'}, { position => 2, residue => 'K' } );
	my $members    = $plugin->_get_matching_isolate_membership( $matching, $membership, 'translate' );
	ok( $members, 'Translated membership resolved' );
	is_deeply( $members->{'isolate_ids'}, [ 1, 2, 3, 4 ],
		'Matching isolates deduplicated across nucleotide sequences' );
	is_deeply( $members->{'allele_ids'}, [ '1', '2', '3' ], 'Actual allele identifiers resolved' );
	is( $members->{'occurrence_count'}, 5, 'Five allele occurrences' );
	is( $members->{'sequence_count'},   2, 'Two nucleotide sequences' );
	is( $members->{'protein_count'},    1, 'One protein' );
};
subtest 'Translated isolate membership pagination' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( pos             => 2 );
	$q->param( residue         => 'K' );
	$q->param( membership_type => 'isolates' );
	$q->param( limit           => 2 );
	$q->param( offset          => 0 );
	my $first = $plugin->_get_isolate_site_members($resource);
	is( $first->{'operation'},      'translate', 'Translation operation retained' );
	is( $first->{'protein_count'},  1,           'Protein count retained' );
	is( $first->{'sequence_count'}, 2,           'Nucleotide sequence count retained' );
	is( $first->{'total'},          4,           'Four matching isolates' );
	is_deeply( $first->{'ids'}, [ 1, 2 ], 'First isolate page' );
	$q->param( offset => 2 );
	my $second = $plugin->_get_isolate_site_members($resource);
	is_deeply( $second->{'ids'}, [ 3, 4 ], 'Second isolate page' );
	$q->param( membership_type => 'alleles' );
	$q->param( offset          => 0 );
	my $alleles = $plugin->_get_isolate_site_members($resource);
	is( $alleles->{'total'}, 3, 'Three distinct alleles' );
	is_deeply( $alleles->{'ids'}, [ '1', '2' ], 'Allele membership paginated' );
};
subtest 'Translated membership independent of weighting' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( pos       => 2 );
	$q->param( residue   => 'K' );
	$q->param( weighting => 'occurrences' );
	my $expected = $plugin->_get_isolate_site_members($resource);

	foreach my $weighting (qw(distinct_sequences distinct_proteins)) {
		$q->param( weighting => $weighting );
		is_deeply( $plugin->_get_isolate_site_members($resource), $expected, "Membership unchanged for $weighting" );
	}
};
subtest 'Invalid translated membership rejected' => sub {
	my $plugin     = make_versioned_isolate_plugin();
	my $membership = make_isolate_inspection_membership();
	my @cases      = (
		{
			id       => 'protein_1',
			sequence => 'MKA',
			weight   => 5
		},
		{
			id         => 'protein_1',
			sequence   => 'MKA',
			weight     => 5,
			allele_ids => ['missing_sequence']
		},
		{
			id         => 'protein_1',
			sequence   => 'MKA',
			weight     => 6,
			allele_ids => [qw(sequence_1 sequence_2)]
		},
		{
			id         => 'protein_1',
			sequence   => 'MKA',
			weight     => 6,
			allele_ids => [qw(sequence_1 sequence_1)]
		}
	);
	foreach my $record (@cases) {
		ok( !$plugin->_get_matching_isolate_membership( [$record], $membership, 'translate' ),
			'Inconsistent protein provenance rejected' );
	}
};
subtest 'Duplicate nucleotide sequence across proteins rejected' => sub {
	my $plugin     = make_versioned_isolate_plugin();
	my $membership = make_isolate_inspection_membership();
	my $records    = [
		{
			id         => 'protein_1',
			sequence   => 'MKA',
			weight     => 3,
			allele_ids => ['sequence_1']
		},
		{
			id         => 'protein_2',
			sequence   => 'MGA',
			weight     => 3,
			allele_ids => ['sequence_1']
		}
	];
	ok( !$plugin->_get_matching_isolate_membership( $records, $membership, 'translate' ),
		'Duplicate nucleotide provenance rejected' );
};
subtest 'Complete isolate membership ignores pagination' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( pos             => 1 );
	$q->param( residue         => 'A' );
	$q->param( membership_type => 'isolates' );
	$q->param( offset          => 2 );
	$q->param( limit           => 1 );
	my $page = $plugin->_get_isolate_site_members($resource);
	is_deeply( $page->{'ids'}, [3], 'Ordinary response paginated' );
	my $all = $plugin->_get_all_isolate_site_members($resource);
	is_deeply( $all->{'ids'}, [ 1, 2, 3, 4 ], 'Complete matching isolate set returned' );
	is( $all->{'total'}, 4, 'Complete isolate count' );
	ok( !exists $all->{'offset'}, 'No pagination offset' );
	ok( !exists $all->{'limit'},  'No pagination limit' );
	$q->param( membership_type => 'alleles' );
	$all = $plugin->_get_all_isolate_site_members($resource);
	is_deeply( $all->{'ids'}, [ '1', '2', '3' ], 'Complete matching allele set returned' );
};
subtest 'Complete translated isolate membership' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( pos             => 2 );
	$q->param( residue         => 'K' );
	$q->param( membership_type => 'isolates' );
	my $all = $plugin->_get_all_isolate_site_members($resource);
	is_deeply( $all->{'ids'}, [ 1, 2, 3, 4 ], 'All isolates encoding matching proteins returned' );
	is( $all->{'protein_count'}, 1, 'Protein count retained' );
	$q->param( membership_type => 'alleles' );
	$all = $plugin->_get_all_isolate_site_members($resource);
	is_deeply( $all->{'ids'}, [ '1', '2', '3' ], 'All alleles encoding matching proteins returned' );
};
subtest 'Large complete isolate membership set' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = {
		dataset_type       => 'isolate_sequences',
		operation          => 'align',
		data_type          => 'DNA',
		acquisition_job_id => 'BIGSdb_12345',
		records            => [
			{
				id       => 'sequence_1',
				sequence => 'AAAA',
				weight   => 100_000
			}
		]
	};
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  { sequence_1 => [ map { { isolate_id => $_, allele_id => '1' } } 1 .. 100_000 ] };
	my $q = $plugin->{'cgi'};
	$q->param( pos             => 1 );
	$q->param( residue         => 'A' );
	$q->param( membership_type => 'isolates' );
	$q->param( limit           => 50 );
	my $page = $plugin->_get_isolate_site_members($resource);
	is( scalar @{ $page->{'ids'} }, 50, 'Ordinary response remains paginated' );
	my $all = $plugin->_get_all_isolate_site_members($resource);
	is( $all->{'total'},           100_000, 'Complete membership count' );
	is( scalar @{ $all->{'ids'} }, 100_000, 'No truncation of complete set' );
	is( $all->{'ids'}->[0],        1,       'First isolate identifier' );
	is( $all->{'ids'}->[-1],       100_000, 'Final isolate identifier' );
};
subtest 'Complete membership requires authorised alignment' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $json   = q();
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_get_inspection_resource = sub {
			return;
		};
		local *BIGSdb::Plugins::LocusExplorer::_get_all_isolate_site_members = sub {
			die 'Unauthorised membership must not be retrieved';
		};
		open( my $fh, '>', \$json ) or die $!;
		local *STDOUT = $fh;
		$plugin->_sequence_inspection('matchingMembers');
	}
	my $response = decode_json($json);
	is( $response->{'status'}, 'unavailable', 'Unauthorised complete membership rejected' );
};
subtest 'Translated isolate landscape enables membership inspection' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $sites  = get_site_stats(
		[
			{ id => 'protein_1', sequence => 'MKA', weight => 5 }, { id => 'protein_2', sequence => 'MGA', weight => 1 }
		],
		{ data_type => 'peptide' }
	);
	my $data = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type       => 'peptide',
			isolate_dataset => 1,
			translation     => 1,
			operation       => 'translate',
			weighting       => 'distinct_proteins',
			job_id          => 'BIGSdb_67890'
		}
	);
	ok( $data->{'inspection_enabled'}, 'Translated inspection enabled' );
	is( $data->{'resource'}->{'operation'}, 'translate',    'Translation inspection operation retained' );
	is( $data->{'resource'}->{'job_id'},    'BIGSdb_67890', 'Translation alignment resource retained' );
};
subtest 'Isolate sequence window retains grouped records and weights' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( start  => 2 );
	$q->param( width  => 2 );
	$q->param( limit  => 2 );
	$q->param( offset => 0 );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'status'},        'ok',                'Window retrieved' );
	is( $result->{'dataset_type'},  'isolate_sequences', 'Dataset identified' );
	is( $result->{'total_records'}, 3,                   'Three distinct sequences' );
	is_deeply(
		$result->{'records'},
		[
			{
				id         => 'sequence_1',
				sequence   => 'AA',
				weight     => 3,
				allele_ids => [ '1', '2' ]
			},
			{
				id         => 'sequence_2',
				sequence   => 'GA',
				weight     => 2,
				allele_ids => ['3']
			}
		],
		'Paginated fragments retain allele identifiers and occurrence weights'
	);
	$q->param( offset => 2 );
	$result = $plugin->_get_sequence_window($resource);
	is_deeply(
		$result->{'records'},
		[
			{
				id         => 'sequence_3',
				sequence   => 'AA',
				weight     => 1,
				allele_ids => ['4']
			}
		],
		'Final sequence page'
	);
};
subtest 'Isolate protein window distinguishes occurrences and sequences' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	my $q        = $plugin->{'cgi'};
	$q->param( start => 1 );
	$q->param( width => 3 );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'operation'}, 'translate', 'Translation retained' );
	is_deeply(
		$result->{'records'}->[0],
		{
			id             => 'protein_1',
			sequence       => 'MKA',
			weight         => 5,
			sequence_count => 2
		},
		'Protein occurrence and nucleotide sequence counts retained'
	);
	ok( !exists $result->{'records'}->[0]->{'allele_count'}, 'Nucleotide groups not misidentified as alleles' );
};
subtest 'Isolate sequence window filtered by residue' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( pos     => 1 );
	$q->param( residue => 'A' );
	$q->param( start   => 2 );
	$q->param( width   => 2 );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'}, 2, 'Two matching sequence groups' );
	is_deeply(
		[ map { $_->{'id'} } @{ $result->{'records'} } ],
		[qw(sequence_1 sequence_2)],
		'Correct residue-filtered groups'
	);
	is_deeply(
		[ map { $_->{'allele_ids'} } @{ $result->{'records'} } ],
		[ [ '1', '2' ], ['3'] ],
		'Actual allele identifiers retained after filtering'
	);
	is( $result->{'start'}, 2, 'Display window independent of filter position' );
};
subtest 'Isolate sequence selection resolves actual allele identifiers' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( selection_mode => 'alleles' );
	$q->param( sequence_ids   => "1\n2\n999" );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'},            1,            'Two alleles resolve to one sequence' );
	is( $result->{'records'}->[0]->{'id'},     'sequence_1', 'Correct grouped sequence selected' );
	is( $result->{'records'}->[0]->{'weight'}, 3,            'Original occurrence weight retained' );
	is_deeply( $result->{'missing_ids'}, ['999'], 'Missing allele identifier reported' );
};
subtest 'Isolate protein selection resolves nucleotide allele provenance' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( selection_mode => 'alleles' );
	$q->param( sequence_ids   => "1\n3\n999" );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'},        1,           'One matching protein group' );
	is( $result->{'records'}->[0]->{'id'}, 'protein_1', 'Alleles resolved through contributing nucleotide sequences' );
	is_deeply( $result->{'missing_ids'}, ['999'], 'Missing allele reported' );
};
subtest 'Explicit isolate protein group selection' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	my $q        = $plugin->{'cgi'};
	$q->param( selection_mode => 'proteins' );
	$q->param( sequence_ids   => "protein_2\nmissing_group" );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'},        1,           'One selected protein group' );
	is( $result->{'records'}->[0]->{'id'}, 'protein_2', 'Correct protein selected' );
	is_deeply( $result->{'missing_ids'}, ['missing_group'], 'Missing protein group reported' );
};
subtest 'Explicit internal sequence group selection rejected' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	my $q        = $plugin->{'cgi'};
	$q->param( selection_mode => 'sequences' );
	$q->param( sequence_ids   => 'sequence_2' );
	ok( !$plugin->_get_sequence_window($resource), 'Internal nucleotide sequence identifiers not accepted' );
};
subtest 'Invalid isolate sequence selection combinations rejected' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $dna     = make_isolate_inspection_resource();
	my $protein = make_isolate_translation_inspection_resource();
	my $q       = $plugin->{'cgi'};
	$q->param( sequence_ids   => 'sequence_1' );
	$q->param( selection_mode => 'proteins' );
	ok( !$plugin->_get_sequence_window($dna), 'Protein group selection rejected for nucleotide alignment' );
	$q->param( selection_mode => 'sequences' );
	ok( !$plugin->_get_sequence_window($protein), 'Sequence group selection rejected for protein alignment' );
	$q->param( pos     => 1 );
	$q->param( residue => 'A' );
	ok( !$plugin->_get_sequence_window($dna), 'Explicit selection cannot be combined with residue filtering' );
};
subtest 'Individual isolate sequence group membership' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( group_id        => 'sequence_1' );
	$q->param( membership_type => 'isolates' );
	$q->param( limit           => 2 );
	$q->param( offset          => 0 );
	my $result = $plugin->_get_isolate_group_members($resource);
	is( $result->{'group_id'},         'sequence_1', 'Group retained' );
	is( $result->{'isolate_count'},    3,            'Three isolates' );
	is( $result->{'allele_count'},     2,            'Two distinct alleles' );
	is( $result->{'occurrence_count'}, 3,            'Three occurrences' );
	is_deeply( $result->{'ids'}, [ 1, 2 ], 'First membership page' );
	$q->param( offset => 2 );
	$result = $plugin->_get_isolate_group_members($resource);
	is_deeply( $result->{'ids'}, [3], 'Final membership page' );
	$q->param( membership_type => 'alleles' );
	$q->param( offset          => 0 );
	$result = $plugin->_get_isolate_group_members($resource);
	is_deeply( $result->{'ids'}, [ '1', '2' ], 'Allele membership' );
};
subtest 'Individual isolate protein group membership' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( group_id        => 'protein_1' );
	$q->param( membership_type => 'isolates' );
	my $result = $plugin->_get_isolate_group_members($resource);
	is( $result->{'protein_count'},    1, 'One protein group' );
	is( $result->{'sequence_count'},   2, 'Two nucleotide sequences' );
	is( $result->{'occurrence_count'}, 5, 'Five occurrences' );
	is( $result->{'isolate_count'},    4, 'Four distinct isolates' );
	is( $result->{'allele_count'},     3, 'Three distinct alleles' );
	is_deeply( $result->{'ids'}, [ 1, 2, 3, 4 ], 'Isolates deduplicated across contributing sequences' );
	$q->param( group_id => 'missing_group' );
	ok( !$plugin->_get_isolate_group_members($resource), 'Unknown protein group rejected' );
};
subtest 'Isolate protein alignment windows do not decode membership unnecessarily' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_get_isolate_alignment_membership = sub {
			die 'Unexpected membership decoding';
		};
		ok( $plugin->_get_sequence_window($resource), 'Unfiltered protein alignment window' );
		$plugin->{'cgi'}->param( pos     => 2 );
		$plugin->{'cgi'}->param( residue => 'K' );
		ok( $plugin->_get_sequence_window($resource), 'Residue-filtered protein alignment window' );
	}
};
subtest 'Isolate nucleotide window requires allele provenance' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	ok( !$plugin->_get_sequence_window($resource), 'Missing membership resource rejected' );
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	ok( $plugin->_get_sequence_window($resource), 'Window available when allele provenance is present' );
};
subtest 'Isolate Sequence Explorer endpoints require authorisation' => sub {
	my $plugin = make_versioned_isolate_plugin();
	foreach my $function (qw(sequenceWindow groupMembers matchingGroupMembers)) {
		my $json = q();
		{
			no warnings 'redefine';
			local *BIGSdb::Plugins::LocusExplorer::_get_inspection_resource = sub {
				return;
			};
			open( my $fh, '>', \$json ) or die $!;
			local *STDOUT = $fh;
			$plugin->_sequence_inspection($function);
		}
		my $response = decode_json($json);
		is( $response->{'status'}, 'unavailable', "$function requires an authorised alignment" );
	}
};
subtest 'Isolate Sequence Explorer exposes appropriate selection controls' => sub {
	my $plugin = make_versioned_isolate_plugin();
	foreach my $operation (qw(align translate)) {
		my $html = q();
		{
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->_print_sequence_explorer(
				100,
				{
					isolate_dataset => 1,
					operation       => $operation
				}
			);
		}
		like( $html, qr/variation_sequence_explorer/x, 'Sequence Explorer rendered' );
		like( $html, qr/sequence_membership_type/x,    'Group membership selector rendered' );
		like( $html, qr/value="alleles"/x,             'Explicit allele selection available' );
		unlike( $html, qr/value="sequences"/x, 'Internal nucleotide sequence selection not offered' );
		if ( $operation eq 'align' ) {
			like( $html, qr/class="sequence_sort"/x, 'Allele sorting selector rendered' );
			like(
				$html,
				qr/<option\ value="identifier"\ selected>Allele\ identifier<\/option>/x,
				'Allele identifier sorting selected by default'
			);
			like( $html, qr/Frequency\ \(highest\ first\)/x, 'Frequency sorting available' );
		} else {
			unlike( $html, qr/class="sequence_sort"/x, 'Redundant protein sorting selector not rendered' );
		}
	}
};
subtest 'Isolate sequence window exposes actual allele identifiers' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'status'}, 'ok', 'Window retrieved' );
	is_deeply( $result->{'records'}->[0]->{'allele_ids'}, [ '1', '2' ], 'Actual allele identifiers retained' );
	is_deeply( $result->{'records'}->[1]->{'allele_ids'}, ['3'],        'Single allele identifier retained' );
	is( $result->{'records'}->[1]->{'id'},     'sequence_2', 'Internal resource identifier unchanged' );
	is( $result->{'records'}->[1]->{'weight'}, 2,            'Occurrence weight retained' );
};

sub make_sortable_isolate_inspection_resource {
	my $resource = make_isolate_inspection_resource();
	$resource->{'records'}->[2]->{'weight'} = 3;
	return $resource;
}

sub make_sortable_sequence_allele_index {
	return {
		sequence_1 => [ '12', '10' ],
		sequence_2 => ['2'],
		sequence_3 => ['3']
	};
}
subtest 'Isolate Sequence Explorer defaults to numerical allele ordering' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_sortable_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'sequence_allele_ids'} =
	  make_sortable_sequence_allele_index();
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'sort_order'}, 'identifier', 'Default identifier ordering' );
	is_deeply(
		[ map { $_->{'id'} } @{ $result->{'records'} } ],
		[qw(sequence_2 sequence_3 sequence_1)],
		'Alleles sorted numerically rather than by acquisition order'
	);
	is_deeply(
		$result->{'records'}->[2]->{'allele_ids'},
		[ '10', '12' ],
		'Allele identifiers within a group sorted numerically'
	);
	is_deeply(
		[ map { $_->{'id'} } @{ $resource->{'records'} } ],
		[qw(sequence_1 sequence_2 sequence_3)],
		'Original alignment order unchanged'
	);
};
subtest 'Isolate Sequence Explorer frequency ordering' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_sortable_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'sequence_allele_ids'} =
	  make_sortable_sequence_allele_index();
	$plugin->{'cgi'}->param( sequence_sort => 'frequency' );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'sort_order'}, 'frequency', 'Frequency ordering retained' );
	is_deeply(
		[ map { $_->{'id'} } @{ $result->{'records'} } ],
		[qw(sequence_3 sequence_1 sequence_2)],
		'Descending frequency with numerical allele identifier tie-break'
	);
	is_deeply(
		[ map { $_->{'weight'} } @{ $result->{'records'} } ],
		[ 3, 3, 2 ],
		'Original occurrence weights retained'
	);
};
subtest 'Alphanumeric allele identifiers sorted lexically' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_sortable_isolate_inspection_resource();
	$plugin->{'datastore'}->{'allele_id_format'} = 'text';
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'sequence_allele_ids'} = {
		sequence_1 => ['A2'],
		sequence_2 => ['A10'],
		sequence_3 => ['B1']
	};
	my $result = $plugin->_get_sequence_window($resource);
	is_deeply( [ map { $_->{'allele_ids'}->[0] } @{ $result->{'records'} } ],
		[qw(A10 A2 B1)], 'Alphanumeric identifiers sorted lexically' );
};
subtest 'Isolate Sequence Explorer sorts before pagination' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_sortable_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'sequence_allele_ids'} =
	  make_sortable_sequence_allele_index();
	my $q = $plugin->{'cgi'};
	$q->param( limit  => 1 );
	$q->param( offset => 0 );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'records'}->[0]->{'id'}, 'sequence_2', 'First sorted record' );
	is( $result->{'total_records'},        3,            'Complete selection count retained' );
	$q->param( offset => 1 );
	$result = $plugin->_get_sequence_window($resource);
	is( $result->{'records'}->[0]->{'id'}, 'sequence_3', 'Second sorted record' );
	$q->param( offset => 2 );
	$result = $plugin->_get_sequence_window($resource);
	is( $result->{'records'}->[0]->{'id'}, 'sequence_1', 'Third sorted record' );
};
subtest 'Residue-filtered isolate alignment retains requested ordering' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_sortable_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'sequence_allele_ids'} =
	  make_sortable_sequence_allele_index();
	my $q = $plugin->{'cgi'};
	$q->param( pos     => 1 );
	$q->param( residue => 'A' );
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'total_records'}, 2, 'Two residue-matching groups' );
	is_deeply(
		[ map { $_->{'id'} } @{ $result->{'records'} } ],
		[qw(sequence_2 sequence_1)],
		'Residue-filtered groups sorted by allele identifier'
	);
	$q->param( sequence_sort => 'frequency' );
	$result = $plugin->_get_sequence_window($resource);
	is_deeply(
		[ map { $_->{'id'} } @{ $result->{'records'} } ],
		[qw(sequence_1 sequence_2)],
		'Residue-filtered groups sorted by frequency'
	);
};
subtest 'Isolate protein Sequence Explorer sorting' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	$resource->{'records'}->[0]->{'id'} = 'protein_10';
	my $result = $plugin->_get_sequence_window($resource);
	is( $result->{'sort_order'}, 'frequency', 'Proteins default to frequency ordering' );
	is_deeply(
		[ map { $_->{'id'} } @{ $result->{'records'} } ],
		[qw(protein_10 protein_2)],
		'Most frequent protein displayed first'
	);
	$plugin->{'cgi'}->param( sequence_sort => 'identifier' );
	$result = $plugin->_get_sequence_window($resource);
	is_deeply(
		[ map { $_->{'id'} } @{ $result->{'records'} } ],
		[qw(protein_2 protein_10)],
		'Protein group numbers sorted numerically'
	);
	$resource->{'records'}->[1]->{'weight'} = 5;
	$plugin->{'cgi'}->param( sequence_sort => 'frequency' );
	$result = $plugin->_get_sequence_window($resource);
	is_deeply(
		[ map { $_->{'id'} } @{ $result->{'records'} } ],
		[qw(protein_2 protein_10)],
		'Equal-frequency proteins sorted by group number'
	);
};
subtest 'Compact allele index avoids membership decoding' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'sequence_allele_ids'} = {
		sequence_1 => [ '1', '2' ],
		sequence_2 => ['3'],
		sequence_3 => ['4']
	};
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_get_isolate_alignment_membership = sub {
			die 'Unexpected membership decoding';
		};
		my $result = $plugin->_get_sequence_window($resource);
		is( $result->{'status'}, 'ok', 'Ordinary nucleotide window uses index' );
		$plugin->{'cgi'}->param( selection_mode => 'alleles' );
		$plugin->{'cgi'}->param( sequence_ids   => "1\n3\n999" );
		$result = $plugin->_get_sequence_window($resource);
		is( $result->{'total_records'}, 2, 'Explicit allele selection uses index' );
		is_deeply( $result->{'missing_ids'}, ['999'], 'Missing allele reported' );
		my $protein_resource = make_isolate_translation_inspection_resource();
		$result = $plugin->_get_sequence_window($protein_resource);
		is( $result->{'total_records'},        1,           'Protein allele selection uses index' );
		is( $result->{'records'}->[0]->{'id'}, 'protein_1', 'Correct protein selected' );
	}
};
subtest 'Legacy explicit allele selection decodes membership once' => sub {
	my $plugin     = make_versioned_isolate_plugin();
	my $resource   = make_isolate_inspection_resource();
	my $membership = make_isolate_inspection_membership();
	my $calls      = 0;
	$plugin->{'cgi'}->param( selection_mode => 'alleles' );
	$plugin->{'cgi'}->param( sequence_ids   => "1\n3" );
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_get_isolate_alignment_membership = sub {
			$calls++;
			return $membership;
		};
		my $result = $plugin->_get_sequence_window($resource);
		is( $result->{'status'},        'ok', 'Legacy resource remains usable' );
		is( $result->{'total_records'}, 2,    'Correct allele groups selected' );
		is_deeply(
			[ map { $_->{'allele_ids'} } @{ $result->{'records'} } ],
			[ [ '1', '2' ], ['3'] ],
			'Allele identifiers available for fragment rendering'
		);
	}
	is( $calls, 1, 'Membership decoded once for selection and display' );
};
subtest 'Compact index and legacy membership produce identical windows' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	my $data     = $plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'};
	$data->{'membership'} = make_isolate_inspection_membership();
	my $legacy = $plugin->_get_sequence_window($resource);
	$data->{'sequence_allele_ids'} = {
		sequence_1 => [ '1', '2' ],
		sequence_2 => ['3'],
		sequence_3 => ['4']
	};
	delete $data->{'membership'};
	my $indexed = $plugin->_get_sequence_window($resource);
	is_deeply( $indexed, $legacy, 'Window response unchanged by resource optimisation' );
};
subtest 'Invalid isolate Sequence Explorer sorting rejected' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'cgi'}->param( sequence_sort => 'invalid' );
	ok( !$plugin->_get_sequence_window($resource), 'Unrecognised sorting mode rejected' );
};
subtest 'Invalid compact allele index rejected' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	my $data     = $plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'};
	$data->{'membership'} = make_isolate_inspection_membership();
	foreach my $index (
		[],
		{},
		{
			sequence_1 => [],
			sequence_2 => ['3'],
			sequence_3 => ['4']
		}
	  )
	{
		$data->{'sequence_allele_ids'} = $index;
		ok( !$plugin->_get_sequence_window($resource), 'Malformed or incomplete index rejected' );
	}
};
subtest 'Sequence definition Sequence Explorer ordering controls unchanged' => sub {
	my $plugin = make_plugin();
	my $html   = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_sequence_explorer(100);
	}
	unlike( $html, qr/class="sequence_sort"/x, 'Isolate-specific sorting control not rendered' );
};
subtest 'Complete isolate allele group membership' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( group_id        => 'sequence_1' );
	$q->param( membership_type => 'isolates' );
	$q->param( limit           => 1 );
	$q->param( offset          => 1 );
	my $page = $plugin->_get_isolate_group_members($resource);
	is_deeply( $page->{'ids'}, [2], 'Ordinary membership paginated' );
	my $all = $plugin->_get_isolate_group_membership($resource);
	is( $all->{'status'},   'ok',         'Complete membership retrieved' );
	is( $all->{'locus'},    'test_locus', 'Locus retained for subset analysis' );
	is( $all->{'group_id'}, 'sequence_1', 'Group identifier retained' );
	is( $all->{'total'},    3,            'Three matching isolates' );
	is_deeply( $all->{'ids'}, [ 1, 2, 3 ], 'All matching isolates returned regardless of pagination' );
	ok( !exists $all->{'offset'}, 'No pagination offset' );
	ok( !exists $all->{'limit'},  'No pagination limit' );
	$q->param( membership_type => 'alleles' );
	$all = $plugin->_get_isolate_group_membership($resource);
	is_deeply( $all->{'ids'}, [ '1', '2' ], 'Complete distinct allele membership returned' );
};
subtest 'Complete isolate protein group membership' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( group_id        => 'protein_1' );
	$q->param( membership_type => 'isolates' );
	$q->param( limit           => 1 );
	$q->param( offset          => 2 );
	my $all = $plugin->_get_isolate_group_membership($resource);
	is( $all->{'operation'},        'translate',  'Translation operation retained' );
	is( $all->{'locus'},            'test_locus', 'Locus retained' );
	is( $all->{'protein_count'},    1,            'One protein group' );
	is( $all->{'sequence_count'},   2,            'Two nucleotide sequences' );
	is( $all->{'occurrence_count'}, 5,            'Five occurrences' );
	is_deeply( $all->{'ids'}, [ 1, 2, 3, 4 ], 'Complete isolate membership deduplicated across sequences' );
	$q->param( membership_type => 'alleles' );
	$all = $plugin->_get_isolate_group_membership($resource);
	is_deeply( $all->{'ids'}, [ '1', '2', '3' ], 'Complete allele membership resolved from protein group' );
};
subtest 'Large complete group membership is not truncated' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$resource->{'records'} = [
		{
			id       => 'sequence_1',
			sequence => 'AAAA',
			weight   => 100_000
		}
	];
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  { sequence_1 => [ map { { isolate_id => $_, allele_id => '1' } } 1 .. 100_000 ] };
	my $q = $plugin->{'cgi'};
	$q->param( group_id        => 'sequence_1' );
	$q->param( membership_type => 'isolates' );
	$q->param( limit           => 50 );
	my $page = $plugin->_get_isolate_group_members($resource);
	is( scalar @{ $page->{'ids'} }, 50, 'Ordinary membership remains paginated' );
	my $all = $plugin->_get_isolate_group_membership($resource);
	is( $all->{'total'},           100_000, 'Complete membership count' );
	is( scalar @{ $all->{'ids'} }, 100_000, 'Complete membership returned' );
	is( $all->{'ids'}->[0],        1,       'First isolate identifier' );
	is( $all->{'ids'}->[-1],       100_000, 'Final isolate identifier' );
};
subtest 'Invalid complete group membership requests rejected' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( group_id => 'missing_group' );
	ok( !$plugin->_get_isolate_group_membership($resource), 'Unknown group rejected' );
	$q->param( group_id        => 'sequence_1' );
	$q->param( membership_type => 'invalid' );
	ok( !$plugin->_get_isolate_group_membership($resource), 'Invalid membership type rejected' );
	$q->param( membership_type => 'isolates' );
	$q->param( pos             => 1 );
	$q->param( residue         => 'A' );
	ok( !$plugin->_get_isolate_group_membership($resource), 'Group request cannot include residue selection' );
	ok( !$plugin->_get_all_isolate_site_members($resource), 'Residue request cannot include group selection' );
};
subtest 'Complete group membership endpoint dispatch' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( group_id        => 'sequence_1' );
	$q->param( membership_type => 'isolates' );
	$q->param( limit           => 1 );
	my $json = q();
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_get_inspection_resource = sub {
			return $resource;
		};
		open( my $fh, '>', \$json ) or die $!;
		local *STDOUT = $fh;
		$plugin->_sequence_inspection('matchingGroupMembers');
	}
	my $result = decode_json($json);
	is( $result->{'status'}, 'ok', 'Complete group endpoint available' );
	is_deeply( $result->{'ids'}, [ 1, 2, 3 ], 'Endpoint returns complete group membership' );
	is( $result->{'locus'}, 'test_locus', 'Locus included in response' );
};
subtest 'Complete isolate group endpoint unavailable for sequence definitions' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	delete $resource->{'dataset_type'};
	my $json = q();
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::LocusExplorer::_get_inspection_resource = sub {
			return $resource;
		};
		open( my $fh, '>', \$json ) or die $!;
		local *STDOUT = $fh;
		$plugin->_sequence_inspection('matchingGroupMembers');
	}
	my $result = decode_json($json);
	is( $result->{'status'}, 'invalid', 'Isolate group endpoint rejected for sequence definition resource' );
};
subtest 'Complete residue membership provides isolate subset selection' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  make_isolate_inspection_membership();
	my $q = $plugin->{'cgi'};
	$q->param( pos             => 1 );
	$q->param( residue         => 'A' );
	$q->param( membership_type => 'isolates' );
	my $result = $plugin->_get_all_isolate_site_members($resource);
	is( $result->{'locus'},           'test_locus', 'Subset locus retained' );
	is( $result->{'operation'},       'align',      'Subset operation retained' );
	is( $result->{'membership_type'}, 'isolates',   'Isolate identifiers requested' );
	is_deeply( $result->{'ids'}, [ 1, 2, 3, 4 ], 'Complete deduplicated isolate subset returned' );
	is( join( "\n", @{ $result->{'ids'} } ), "1\n2\n3\n4", 'Identifiers suitable for custom isolate selection' );
};
subtest 'Complete group membership uses JSON response' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'cgi'}->param( function => 'matchingGroupMembers' );
	my $values = $plugin->get_initiation_values;
	is( $values->{'type'}, 'json', 'JSON response selected' );
	ok( $values->{'noCache'},           'Membership response not cached' );
	ok( !exists $values->{'pluginCSS'}, 'No stylesheet declaration' );
};

sub capture_sequence_download {
	my ($plugin) = @_;
	my $output = q();
	{
		open( my $fh, '>', \$output ) or die $!;
		local *STDOUT = $fh;
		$plugin->_sequence_download;
	}
	return $output;
}
subtest 'Acquired allele FASTA uses actual allele identifiers' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $q = $plugin->{'cgi'};
	$q->param( job_id => $job_id );
	$q->param( export => 'alleles' );
	my $output = capture_sequence_download($plugin);
	is( $output, ">1\nATGAAA\n", 'One FASTA record for the designated allele' );
	unlike( $output, qr/sequence_1/x, 'Internal sequence group identifier not exposed as FASTA identifier' );
	is( $plugin->{'datastore'}->{'visibility_count_queries'}, 1, 'Current isolate visibility validated' );
};
subtest 'Acquired allele membership retains all occurrences' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $q = $plugin->{'cgi'};
	$q->param( job_id => $job_id );
	$q->param( export => 'allele_membership' );
	my $output   = capture_sequence_download($plugin);
	my @expected = ( join( "\t", qw(allele_id isolate_id) ), join( "\t", '1', 1 ), join( "\t", '1', 2 ) );
	is( $output, join( "\n", @expected ) . "\n", 'Both isolate occurrences retained in membership file' );
};
subtest 'Export retains distinct allele identifiers sharing a sequence' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_inspection_resource();
	my $plan     = $plugin->_get_isolate_export_plan(
		{
			operation  => 'align',
			records    => $resource->{'records'},
			membership => make_isolate_inspection_membership()
		}
	);
	ok( $plan, 'Export plan constructed' );
	is_deeply(
		$plan->{'fasta'},
		[
			{ id => '1', sequence => 'AAAA' },
			{ id => '2', sequence => 'AAAA' },
			{ id => '3', sequence => 'AGAA' },
			{ id => '4', sequence => 'GAAA' }
		],
		'Each distinct allele identifier has a FASTA record'
	);
};
subtest 'Aligned allele FASTA retains alignment gaps' => sub {
	my ( $plugin, $job_id ) = make_acquired_alignment_plugin();
	$plugin->{'jobManager'}->{'data'}->{$job_id}->{'alignment'} = [
		{
			id       => 'sequence_1',
			sequence => 'ATG-AAA',
			weight   => 2
		}
	];
	my $q = $plugin->{'cgi'};
	$q->param( job_id => $job_id );
	$q->param( export => 'allele_alignment' );
	is( capture_sequence_download($plugin), ">1\nATG-AAA\n",
		'Aligned sequence exported with actual allele identifier' );
};

sub make_translation_export_plugin {
	my ( $plugin, $job_id, $acquisition_id ) = make_acquired_alignment_plugin();
	my $manager = $plugin->{'jobManager'};
	$manager->{'params'}->{$job_id}->{'operation'}    = 'translate';
	$manager->{'data'}->{$job_id}->{'protein_groups'} = [
		{
			id         => 'protein_1',
			sequence   => 'MK',
			weight     => 2,
			allele_ids => ['sequence_1']
		}
	];
	$manager->{'data'}->{$job_id}->{'alignment'} = [
		{
			id         => 'protein_1',
			sequence   => 'MK',
			weight     => 2,
			allele_ids => ['sequence_1']
		}
	];
	$plugin->{'cgi'}->param( job_id => $job_id );
	return ( $plugin, $job_id, $acquisition_id );
}
subtest 'Distinct and aligned protein FASTA exports' => sub {
	my ( $plugin, $job_id ) = make_translation_export_plugin();
	my $q = $plugin->{'cgi'};
	$q->param( export => 'proteins' );
	is( capture_sequence_download($plugin), ">protein_1\nMK\n", 'Distinct protein exported once' );
	$plugin->{'jobManager'}->{'data'}->{$job_id}->{'alignment'}->[0]->{'sequence'} =
	  'M-K';
	$q->param( export => 'protein_alignment' );
	is( capture_sequence_download($plugin), ">protein_1\nM-K\n", 'Aligned protein retains the same identifier' );
};
subtest 'Protein export resolves allele and isolate provenance' => sub {
	my ($plugin) = make_translation_export_plugin();
	$plugin->{'cgi'}->param( export => 'protein_membership' );
	my @expected = (
		join( "\t", qw(protein_group allele_id isolate_id status) ),
		join( "\t", 'protein_1', '1', 1, 'included' ),
		join( "\t", 'protein_1', '1', 2, 'included' )
	);
	is(
		capture_sequence_download($plugin),
		join( "\n", @expected ) . "\n",
		'Protein membership links all isolate occurrences to FASTA identifier'
	);
};
subtest 'Protein export retains all contributing nucleotide groups' => sub {
	my $plugin   = make_versioned_isolate_plugin();
	my $resource = make_isolate_translation_inspection_resource();
	my $plan     = $plugin->_get_isolate_export_plan(
		{
			operation  => 'translate',
			records    => $resource->{'records'},
			membership => make_isolate_inspection_membership()
		}
	);
	ok( $plan, 'Protein export plan constructed' );
	is( scalar @{ $plan->{'fasta'} }, 2, 'Two distinct protein records' );
	is_deeply(
		$plan->{'sequence_groups'},
		{
			sequence_1 => {
				protein_group => 'protein_1',
				fasta_id      => 'protein_1'
			},
			sequence_2 => {
				protein_group => 'protein_1',
				fasta_id      => 'protein_1'
			},
			sequence_3 => {
				protein_group => 'protein_2',
				fasta_id      => 'protein_2'
			}
		},
		'All nucleotide groups linked to their translated protein'
	);
};
subtest 'Empty translations retained in membership but excluded from FASTA' => sub {
	my ( $plugin, $job_id ) = make_translation_export_plugin();
	my $data = $plugin->{'jobManager'}->{'data'}->{$job_id};
	$data->{'protein_groups'}->[0]->{'sequence'} = q();
	$data->{'alignment'} = [];
	my $q = $plugin->{'cgi'};
	$q->param( export => 'protein_membership' );
	my @expected = (
		join( "\t", qw(protein_group allele_id isolate_id status) ),
		join( "\t", 'protein_1', '1', 1, 'empty_translation' ),
		join( "\t", 'protein_1', '1', 2, 'empty_translation' )
	);
	is(
		capture_sequence_download($plugin),
		join( "\n", @expected ) . "\n",
		'Empty translation occurrences retained with explicit status'
	);
	$q->param( export => 'proteins' );
	like( capture_sequence_download($plugin), qr/\AERROR:/x, 'No empty FASTA records exported' );
};
subtest 'Sequence exports independent of analytical weighting' => sub {
	my ($plugin) = make_translation_export_plugin();
	my $q = $plugin->{'cgi'};
	$q->param( export    => 'protein_membership' );
	$q->param( weighting => 'occurrences' );
	my $expected = capture_sequence_download($plugin);
	foreach my $weighting (qw(distinct_sequences distinct_proteins)) {
		$q->param( weighting => $weighting );
		is( capture_sequence_download($plugin), $expected, "Complete provenance unchanged for $weighting" );
	}
};
subtest 'Incomplete or inconsistent export provenance rejected' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my %mutations = (
		missing_group => sub {
			my ( $resource, $membership ) = @_;
			delete $membership->{'sequence_1'};
		},
		incorrect_weight => sub {
			my ($resource) = @_;
			$resource->{'records'}->[0]->{'weight'} = 10;
		},
		missing_allele => sub {
			my ( $resource, $membership ) = @_;
			delete $membership->{'sequence_1'}->[0]->{'allele_id'};
		},
		duplicate_group => sub {
			my ($resource) = @_;
			push @{ $resource->{'records'} }, $resource->{'records'}->[0];
		}
	);
	foreach my $case ( sort keys %mutations ) {
		my $resource   = make_isolate_inspection_resource();
		my $membership = make_isolate_inspection_membership();
		$mutations{$case}->( $resource, $membership );
		ok(
			!$plugin->_get_isolate_export_plan(
				{
					operation  => 'align',
					records    => $resource->{'records'},
					membership => $membership
				}
			),
			"$case rejected"
		);
	}
};
subtest 'Protein export rejects incompatible alignment' => sub {
	my ( $plugin, $job_id ) = make_translation_export_plugin();
	my $data = $plugin->{'jobManager'}->{'data'}->{$job_id};
	$data->{'alignment'}->[0]->{'id'} = 'protein_999';
	$plugin->{'cgi'}->param( export => 'protein_alignment' );
	like( capture_sequence_download($plugin), qr/\AERROR:/x, 'Alignment with unknown protein group rejected' );
};
subtest 'Acquisition export rejected after isolate visibility changes' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	$plugin->{'datastore'}->{'isolates'} = [1];
	$plugin->{'cgi'}->param( export => 'allele_membership' );
	my $output = capture_sequence_download($plugin);
	like( $output, qr/\AERROR:/x, 'Download rejected' );
	unlike( $output, qr/allele_id\tisolate_id/x, 'No membership data disclosed' );
};
subtest 'Protein export rejected after isolate visibility changes' => sub {
	my ($plugin) = make_translation_export_plugin();
	$plugin->{'datastore'}->{'isolates'} = [1];
	$plugin->{'cgi'}->param( export => 'protein_membership' );
	like( capture_sequence_download($plugin),
		qr/\AERROR:/x, 'Protein membership download revalidates acquisition visibility' );
};
subtest 'Sequence downloads require correct ownership and database' => sub {
	my %mutations = (
		username => sub {
			my ($plugin) = @_;
			$plugin->{'username'} = 'other_user';
		},
		instance => sub {
			my ($plugin) = @_;
			$plugin->{'instance'} = 'other_db';
		},
		session => sub {
			my ($plugin) = @_;
			$plugin->{'analysis_owner'} = {
				type   => 'session',
				digest => 'other_session'
			};
		},
		expired => sub {
			my ( $plugin, $job_id ) = @_;
			delete $plugin->{'jobManager'}->{'jobs'}->{$job_id};
		},
		unfinished => sub {
			my ( $plugin, $job_id ) = @_;
			$plugin->{'jobManager'}->{'jobs'}->{$job_id}->{'status'} = 'started';
		}
	);
	foreach my $case ( sort keys %mutations ) {
		my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
		$mutations{$case}->( $plugin, $job_id );
		$plugin->{'cgi'}->param( export => 'allele_membership' );
		like( capture_sequence_download($plugin), qr/\AERROR:/x, "$case download rejected" );
	}
};
subtest 'Sequence download types restricted to compatible jobs' => sub {
	my ($plugin) = make_acquisition_plugin('finished');
	foreach my $type (qw(input membership isolate_ids proteins protein_alignment invalid)) {
		$plugin->{'cgi'}->param( export => $type );
		like( capture_sequence_download($plugin), qr/\AERROR:/x, "Incompatible export $type rejected" );
	}
};
subtest 'Sequence downloads use non-cacheable attachments' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $q      = $plugin->{'cgi'};
	$q->param( function => 'sequenceDownload' );
	$q->param( job_id   => 'BIGSdb_12345' );
	$q->param( export   => 'allele_membership' );
	my $values = $plugin->get_initiation_values;
	is( $values->{'type'},       'text',                               'Plain text response selected' );
	is( $values->{'attachment'}, 'BIGSdb_12345_allele_membership.tsv', 'Safe attachment filename' );
	ok( $values->{'noCache'},          'Response expiry suppressed' );
	ok( $values->{'noStore'},          'Cache storage prohibited' );
	ok( !exists $values->{'pluginJS'}, 'No JavaScript declaration for download' );
	$q->param( job_id => '../invalid' );
	$values = $plugin->get_initiation_values;
	is( $values->{'attachment'}, 'locus_explorer.txt', 'Invalid job identifier not incorporated into filename' );
};
subtest 'Sequence download links generated without decoding job resources' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $html   = q();
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	{
		no warnings 'redefine';
		local *MockAsyncJobManager::get_job_data = sub {
			die 'Unexpected resource decoding';
		};
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		my $exports = $plugin->_get_isolate_export_files( 'BIGSdb_12345', 'BIGSdb_67890', 'translate', 1 );
		is( scalar @$exports, 5, 'Five sequence export descriptors' );
		$plugin->_print_analysis_downloads( [], [], $exports );
	}
	foreach my $type (qw(alleles allele_membership proteins protein_alignment protein_membership)) {
		like( $html, qr/export=\Q$type\E"/x, "$type download link available" );
	}
	like( $html, qr/id="resultsfooter"/x,       'Standard downloads section' );
	like( $html, qr/class="grid\ scrollable"/x, 'Standard downloads grid' );
	my $file_count = () = $html =~ /class="file_output"/gx;
	is( $file_count, 5, 'All exports use standard file output styling' );
	unlike( $html, qr{/tmp/}x,                         'No public temporary file links' );
	unlike( $html, qr/<h3>Sequence\ downloads<\/h3>/x, 'No separate sequence download section' );
};
subtest 'Encoded allele FASTA identifiers retained in membership when required' => sub {
	my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
	my $membership =
	  $plugin->{'jobManager'}->{'data'}->{$job_id}->{'membership'};
	foreach my $member ( @{ $membership->{'sequence_1'} } ) {
		$member->{'allele_id'} = 'A/2';
	}
	my $q = $plugin->{'cgi'};
	$q->param( export => 'alleles' );
	is( capture_sequence_download($plugin), ">A%2F2\nATGAAA\n", 'Unusual allele identifier encoded in FASTA header' );
	$q->param( export => 'allele_membership' );
	my @expected = (
		join( "\t", qw(allele_id isolate_id fasta_id) ),
		join( "\t", 'A/2', 1, 'A%2F2' ),
		join( "\t", 'A/2', 2, 'A%2F2' )
	);
	is(
		capture_sequence_download($plugin),
		join( "\n", @expected ) . "\n",
		'Membership retains original and encoded identifiers'
	);
};
subtest 'Isolate variation downloads combine statistics and sequence exports' => sub {
	foreach my $operation (qw(align translate)) {
		my $plugin = make_versioned_isolate_plugin();
		$plugin->{'config'}->{'tmp_dir'}     = tempdir( CLEANUP => 1 );
		$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
		my $data_type = $operation eq 'translate' ? 'peptide' : 'DNA';
		my $sequence  = $operation eq 'translate' ? 'MK'      : 'ATGAAA';
		my $sites =
		  get_site_stats( [ { id => 'test', sequence => $sequence, weight => 2 } ], { data_type => $data_type } );
		my $exports = $plugin->_get_isolate_export_files( 'BIGSdb_12345', 'BIGSdb_67890', $operation, 1 );
		my $html    = q();
		{
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->_print_isolate_variation_downloads( $sites, 'occurrences', $exports, $data_type );
		}
		my $sections = () = $html =~ /id="resultsfooter"/gx;
		is( $sections, 1, "Single Downloads section for $operation" );
		my $file_count = () = $html =~ /class="file_output"/gx;
		is( $file_count, $operation eq 'translate' ? 7 : 5, "Statistical and sequence files combined for $operation" );
		like( $html, qr/Alignment\ position\ statistics/x, 'Position statistics retained' );
		like( $html, qr/Residue\ counts\ by\ position/x,   'Residue statistics retained' );
		like( $html, qr/export=alleles"/x,                 'Allele FASTA download included' );
		like( $html, qr/export=allele_membership"/x,       'Membership download included' );

		if ( $operation eq 'translate' ) {
			like( $html, qr/export=protein_alignment"/x, 'Protein alignment download included' );
		} else {
			like( $html, qr/export=allele_alignment"/x, 'Allele alignment download included' );
		}
		unlike( $html, qr/Detailed\ residue\ frequency\ table/x,
			'No detailed frequency table for invariant alignment' );
	}
};
subtest 'Isolate codon downloads combine statistics and sequence exports' => sub {
	my $plugin = make_versioned_isolate_plugin();
	$plugin->{'config'}->{'tmp_dir'}     = tempdir( CLEANUP => 1 );
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	my $stats = BIGSdb::SequenceAnalysis::get_codon_usage( [ { sequence => 'ATGAAA', weight => 2 } ],
		{ translation_table => 11 } );
	my $exports = $plugin->_get_isolate_export_files('BIGSdb_12345');
	my $html    = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_codon_downloads( $stats, 'occurrences', $exports );
	}
	my $sections = () = $html =~ /id="resultsfooter"/gx;
	is( $sections, 1, 'Single Downloads section' );
	my $file_count = () = $html =~ /class="file_output"/gx;
	is( $file_count, 4, 'Two statistical and two sequence downloads' );
	like( $html, qr/Codon\ usage\ summary/x,     'Codon summary retained' );
	like( $html, qr/export=alleles"/x,           'Allele FASTA download included' );
	like( $html, qr/export=allele_membership"/x, 'Membership download included' );
};
subtest 'Sequence downloads available without valid codons' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $dataset = {
		job_id  => 'BIGSdb_12345',
		locus   => 'test_locus',
		records => [ { id => 'sequence_1', sequence => 'NNN', weight => 2 } ]
	};
	my $html = q();
	{
		no warnings qw(redefine once);
		local *BIGSdb::Plugins::LocusExplorer::_print_codon_summary = sub {
			return;
		};
		local *BIGSdb::Plugins::LocusExplorer::print_bad_status = sub {
			return;
		};
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_isolate_codon_usage( $dataset, { orf => 1 } );
	}
	like( $html, qr/id="resultsfooter"/x, 'Downloads section retained' );
	my $file_count = () = $html =~ /class="file_output"/gx;
	is( $file_count, 2, 'Only sequence and membership downloads available' );
	like( $html, qr/export=alleles"/x,           'Allele FASTA download retained' );
	like( $html, qr/export=allele_membership"/x, 'Membership download retained' );
};
subtest 'Empty translations retain appropriate sequence downloads' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $exports = $plugin->_get_isolate_export_files( 'BIGSdb_12345', 'BIGSdb_67890', 'translate', 0 );
	is_deeply(
		[ map { $_->{'filename'} } @$exports ],
		[ 'BIGSdb_12345_alleles.fasta', 'BIGSdb_12345_allele_membership.tsv', 'BIGSdb_67890_protein_membership.tsv' ],
		'Original alleles and provenance available without empty protein FASTA files'
	);
};
subtest 'Site Explorer link available in selected position panel' => sub {
	my $plugin = make_plugin();
	my $html   = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_selected_site_panel;
	}
	like(
		$html,
		qr/<a\b[^>]*class="[^"]*\bvariation_site_link\b[^"]*"[^>]*>/x,
		'Site Explorer link rendered in selected position panel'
	);
};
subtest 'Frequency table does not render separate downloads section' => sub {
	my $plugin = make_plugin();
	$plugin->{'config'}->{'tmp_dir'} = tempdir( CLEANUP => 1 );
	my ( $html, $filename ) = $plugin->get_freq_table( { 1 => { A => 10, G => 2 } }, { data_type => 'DNA' } );
	like( $html, qr/<table\b[^>]*class="[^"]*\btablesorter\b[^"]*"/x, 'Frequency table rendered' );
	unlike( $html, qr/resultsfooter/x,  'No separate downloads section' );
	unlike( $html, qr/class="td[12]"/x, 'No manual row striping' );
	ok( -f "$plugin->{'config'}->{'tmp_dir'}/$filename", 'Residue frequency file generated' );
};
subtest 'Variation downloads include detailed residue frequencies' => sub {
	my $plugin = make_plugin();
	$plugin->{'config'}->{'tmp_dir'} = tempdir( CLEANUP => 1 );
	my $records = [ { id => '1', sequence => 'AAAA' }, { id => '2', sequence => 'GAAA' } ];
	my $sites   = get_site_stats( $records, { data_type => 'DNA' } );
	my ( undef, $filename ) = $plugin->get_freq_table( { 1 => { A => 1, G => 1 } }, { data_type => 'DNA' } );
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_variation_downloads(
			$records, $sites, 'DNA',
			[
				{
					filename    => $filename,
					description => 'Residue frequencies'
				}
			]
		);
	}
	my $sections = () = $html =~ /id="resultsfooter"/gx;
	is( $sections, 1, 'Single Downloads section' );
	my $files = () = $html =~ /class="file_output"/gx;
	is( $files, 6, 'All six downloads combined' );
	like( $html, qr/Residue\ frequencies/x, 'Detailed frequencies included' );
	like( $html, qr/Sequence\ alignment/x,  'Alignment download retained' );
};
subtest 'Isolate detailed frequencies respect analytical weighting' => sub {
	my @cases = (
		{
			data_type => 'DNA',
			operation => 'align',
			residue   => 'G',
			weighting => 'occurrences',
			weights   => [ 9, 1 ],
			percent   => 90
		},
		{
			data_type => 'DNA',
			operation => 'align',
			residue   => 'G',
			weighting => 'distinct_sequences',
			weights   => [ 1, 1 ],
			percent   => 50
		},
		{
			data_type => 'peptide',
			operation => 'align',
			residue   => 'V',
			weighting => 'occurrences',
			weights   => [ 9, 1 ],
			percent   => 90
		},
		{
			data_type => 'peptide',
			operation => 'translate',
			residue   => 'V',
			weighting => 'occurrences',
			weights   => [ 9, 1 ],
			percent   => 90
		},
		{
			data_type => 'peptide',
			operation => 'translate',
			residue   => 'V',
			weighting => 'distinct_sequences',
			weights   => [ 3, 1 ],
			percent   => 75
		},
		{
			data_type => 'peptide',
			operation => 'translate',
			residue   => 'V',
			weighting => 'distinct_proteins',
			weights   => [ 1, 1 ],
			percent   => 50
		}
	);
	foreach my $case (@cases) {
		my $plugin  = make_versioned_isolate_plugin();
		my $tmp_dir = tempdir( CLEANUP => 1 );
		$plugin->{'config'}->{'tmp_dir'} = $tmp_dir;
		my $records = [
			{
				id       => 'group_1',
				sequence => 'AA',
				weight   => $case->{'weights'}->[0]
			},
			{
				id       => 'group_2',
				sequence => $case->{'residue'} . 'A',
				weight   => $case->{'weights'}->[1]
			}
		];
		my $sites   = get_site_stats( $records, { data_type => $case->{'data_type'} } );
		my $exports = $plugin->_get_isolate_export_files( 'BIGSdb_12345', 'BIGSdb_67890', $case->{'operation'}, 1 );
		my $original_count = scalar @$exports;
		my $html           = q();
		{
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->_print_isolate_variation_downloads( $sites, $case->{'weighting'}, $exports, $case->{'data_type'} );
		}
		my $description = join ' ', @{$case}{qw(data_type operation weighting)};
		like( $html, qr/Detailed\ residue\ frequency\ table/x, "Detailed table rendered: $description" );
		my $sections = () = $html =~ /id="resultsfooter"/gx;
		is( $sections, 1, 'Single Downloads section' );
		my $file_count = () = $html =~ /class="file_output"/gx;
		is(
			$file_count,
			$case->{'operation'} eq 'translate' ? 8 : 6,
			'Frequency download included with existing downloads'
		);
		is( scalar @$exports, $original_count, 'Original export descriptors unchanged' );
		my ($filename) = $html =~ m{href="/tmp/([^"]+)"[^>]*>Residue\ frequencies\ \([^)]*\)</a>}x;
		ok( defined $filename, 'Frequency download filename retrieved' );
		next if !defined $filename;
		open( my $fh, '<', "$tmp_dir/$filename" ) or die $!;
		my @lines = <$fh>;
		close $fh;
		chomp @lines;
		is( scalar @lines, 2, 'Header and one polymorphic position only' );
		my @columns = split /\t/x, $lines[0], -1;
		my @values  = split /\t/x, $lines[1], -1;
		my %row;
		@row{@columns} = @values;
		is( $row{'Position'},           1,                       'Correct polymorphic position' );
		is( $row{'A'},                  $case->{'weights'}->[0], 'Correct weighted residue count' );
		is( $row{ $case->{'residue'} }, $case->{'weights'}->[1], 'Correct alternative residue count' );
		cmp_ok( $row{'%A'}, '==', $case->{'percent'}, "Correct weighted percentage: $description" );
		cmp_ok(
			$row{ '%' . $case->{'residue'} },
			'==',
			100 - $case->{'percent'},
			'Correct alternative residue percentage'
		);
	}
};
subtest 'Invalid frequency table inputs rejected' => sub {
	my $plugin = make_plugin();
	foreach my $freqs ( undef, [], {} ) {
		my ( $html, $filename ) = $plugin->get_freq_table( $freqs, { data_type => 'DNA' } );
		ok( !defined $html,     'No frequency table generated' );
		ok( !defined $filename, 'No frequency file generated' );
	}
};
subtest 'Sequence definition codon usage does not require EMBOSS' => sub {
	my $plugin = make_plugin();
	delete $plugin->{'config'}->{'emboss_path'};
	my $locus_info = {
		data_type       => 'DNA',
		coding_sequence => 1
	};
	{
		no warnings qw(redefine once);
		local *BIGSdb::Plugins::LocusExplorer::_does_seq_length_vary = sub {
			return 0;
		};
		my $analyses = $plugin->_get_available_analyses( 'test_locus', $locus_info, ['1'] );
		ok( scalar grep { $_ eq 'codon' } @$analyses, 'Codon usage available without EMBOSS' );
		$locus_info->{'coding_sequence'} = 0;
		$analyses = $plugin->_get_available_analyses( 'test_locus', $locus_info, ['1'] );
		ok( !( grep { $_ eq 'codon' } @$analyses ), 'Codon usage unavailable for non-coding loci' );
		$locus_info->{'data_type'}       = 'peptide';
		$locus_info->{'coding_sequence'} = 1;
		$analyses                        = $plugin->_get_available_analyses( 'test_locus', $locus_info, ['1'] );
		ok( !( grep { $_ eq 'codon' } @$analyses ), 'Codon usage unavailable for peptide loci' );
	}
};
subtest 'Sequence definition codon usage metrics' => sub {
	my $plugin = make_plugin();
	my $stats  = BIGSdb::SequenceAnalysis::get_codon_usage(
		[ { id => '1', sequence => 'ATGAAA' }, { id => '2', sequence => 'ATGAAG' } ] );
	my $metrics = $plugin->_get_codon_metrics( $stats, 'allele_definitions' );
	my %values  = map { $_->[0] => $_->[1] } @$metrics;
	is( $values{'Allele definitions analysed'}, 2, 'Each allele definition contributes once' );
	is( $values{'Unambiguous codons'},          4, 'Correct total codon count' );
	ok( !exists $values{'Allele occurrences analysed'}, 'No isolate-specific metric label' );
};
subtest 'Sequence definition codon usage respects ORF and genetic code' => sub {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'codon_table'} = 4;
	my $stats;
	my $weighting;
	{
		no warnings qw(redefine once);
		local *BIGSdb::Plugins::LocusExplorer::_print_codon_summary = sub {
			( undef, undef, $stats, $weighting ) = @_;
			return;
		};
		local *BIGSdb::Plugins::LocusExplorer::_print_codon_charts = sub {
			return;
		};
		local *BIGSdb::Plugins::LocusExplorer::_print_codon_table = sub {
			return;
		};
		local *BIGSdb::Plugins::LocusExplorer::_print_codon_downloads = sub {
			return;
		};
		$plugin->_print_codon_usage(
			'test_locus',
			[ { id => '1', sequence => 'ATGATGG' } ],
			{ orf => 2 },
			'allele_definitions'
		);
	}
	is( $stats->{'orf'},               2,                    'Locus ORF applied' );
	is( $stats->{'translation_table'}, 4,                    'Configured genetic code applied' );
	is( $weighting,                    'allele_definitions', 'Correct analytical weighting' );
	my %codons = map { $_->{'codon'} => $_ } @{ $stats->{'codons'} };
	is( $codons{'TGA'}->{'count'},      1,   'Correct first codon' );
	is( $codons{'TGG'}->{'count'},      1,   'Correct second codon' );
	is( $codons{'TGA'}->{'amino_acid'}, 'W', 'Alternative genetic code respected' );
};
subtest 'Sequence definition codon usage renders shared analysis' => sub {
	my $plugin = make_plugin();
	$plugin->{'config'}->{'tmp_dir'} = tempdir( CLEANUP => 1 );
	delete $plugin->{'config'}->{'emboss_path'};
	my $context = {
		locus      => 'test_locus',
		locus_info => {
			data_type       => 'DNA',
			coding_sequence => 1,
			orf             => 1
		},
		selection => {
			mode       => 'custom',
			allele_ids => [ '1', '2' ]
		},
		analysis => 'codon'
	};
	my $html = q();
	{
		no warnings qw(redefine once);
		local *BIGSdb::Plugins::LocusExplorer::_get_defined_allele_records = sub {
			return [ { id => '1', sequence => 'ATGAAA' }, { id => '2', sequence => 'ATGAAG' } ];
		};
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_dispatch_analysis($context);
	}
	like( $html, qr/id="codon_summary"/x,            'Codon summary rendered' );
	like( $html, qr/Allele\ definitions\ analysed/x, 'Correct sequence definition terminology' );
	like( $html, qr/locus_codon_gc_chart/x,          'GC content chart rendered' );
	like( $html, qr/locus_codon_amino_acid_chart/x,  'Amino acid composition chart rendered' );
	like( $html, qr/locus_codon_rscu_chart/x,        'RSCU chart rendered' );
	like( $html, qr/id="le_codon_colouring"/x,       'Amino acid property colouring available' );
	like( $html, qr/id="codon_table"/x,              'Codon usage table rendered' );
	my $sections = () = $html =~ /id="resultsfooter"/gx;
	is( $sections, 1, 'Single Downloads section' );
	my $files = () = $html =~ /class="file_output"/gx;
	is( $files, 2, 'Both statistical downloads available' );
	unlike( $html, qr/export=allele_membership/x,   'No isolate-specific membership export' );
	unlike( $html, qr/EMBOSS\ is\ not\ installed/x, 'No EMBOSS dependency' );
};
subtest 'Codon statistics identical for equivalent analytical weights' => sub {
	my $plugin             = make_plugin();
	my $definition_records = [ { id => '1', sequence => 'ATGAAA' }, { id => '2', sequence => 'ATGAAG' } ];
	my $isolate_records    = [
		{ id => 'sequence_1', sequence => 'ATGAAA', weight => 1 },
		{ id => 'sequence_2', sequence => 'ATGAAG', weight => 1 }
	];
	my $definition_stats = BIGSdb::SequenceAnalysis::get_codon_usage($definition_records);
	my $isolate_stats    = BIGSdb::SequenceAnalysis::get_codon_usage($isolate_records);
	is_deeply(
		$plugin->_get_codon_rows($definition_stats),
		$plugin->_get_codon_rows($isolate_stats),
		'Identical codon statistics for equivalent sequence sets'
	);
	is_deeply(
		$plugin->_get_codon_chart_data($definition_stats),
		$plugin->_get_codon_chart_data($isolate_stats),
		'Identical chart data for equivalent sequence sets'
	);
};
subtest 'Sequence definition codon usage handles unavailable sequences' => sub {
	my $plugin = make_plugin();
	my $html   = q();
	{
		no warnings qw(redefine once);
		local *BIGSdb::Plugins::LocusExplorer::_get_defined_allele_records = sub {
			return [];
		};
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_codon(
			{
				locus      => 'test_locus',
				locus_info => { data_type  => 'DNA' },
				selection  => { allele_ids => ['1'] }
			}
		);
	}
	like( $html, qr/No\ sequences\ available\ for\ analysis/x, 'Unavailable sequences reported' );
	unlike( $html, qr/id="codon_table"/x, 'No empty codon table' );
};
subtest 'Sequence definition translation weighting' => sub {
	my $plugin = make_plugin();
	is( $plugin->_get_translation_weighting, 'allele_definitions', 'Allele definitions weighted by default' );
	$plugin->{'cgi'}->param( weighting => 'distinct_proteins' );
	is( $plugin->_get_translation_weighting, 'distinct_proteins', 'Distinct protein weighting supported' );
	foreach my $weighting (qw(occurrences distinct_sequences invalid)) {
		$plugin->{'cgi'}->param( weighting => $weighting );
		is( $plugin->_get_translation_weighting,
			'allele_definitions', "Unsupported weighting $weighting falls back to allele definitions" );
	}
};
subtest 'Protein characteristics support allele definition weighting' => sub {
	my $plugin = make_plugin();
	my $groups = [
		{
			id         => 'protein_1',
			sequence   => 'AAAA',
			weight     => 9,
			allele_ids => [ 1 .. 9 ]
		},
		{
			id         => 'protein_2',
			sequence   => 'VV',
			weight     => 1,
			allele_ids => ['10']
		}
	];
	foreach my $weighting (qw(allele_definitions distinct_proteins)) {
		my $records = $plugin->_get_weighted_protein_records( $groups, $weighting );
		is_deeply(
			[ map { $_->{'weight'} } @$records ],
			$weighting eq 'allele_definitions'
			? [ 9, 1 ]
			: [ 1, 1 ],
			"Correct protein weights for $weighting"
		);
		my $html = q();
		{
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->_print_protein_characteristics( 'test_locus', $groups, $weighting );
		}
		like( $html, qr/id="protein_characteristics"/x, 'Protein characteristics dashboard rendered' );
		like( $html, qr/locus_length_chart/x,           'Protein length distribution rendered' );
		like( $html, qr/locus_composition_chart/x,      'Residue composition rendered' );
		like( $html, qr/le_codon_colouring/x,           'Amino acid property colouring available' );
		unlike( $html, qr/locus_registration_chart/x, 'No inappropriate protein registration chart' );
	}
	is( $groups->[0]->{'weight'}, 9, 'Original protein group weights unchanged' );
};
subtest 'Translation selects the requested weighted site statistics' => sub {
	my $plugin = make_plugin();
	my $records =
	  [ { id => 'protein_1', sequence => 'MA', weight => 9 }, { id => 'protein_2', sequence => 'MV', weight => 1 } ];
	my $resources = {
		site_stats        => get_site_stats( $records,                                    { data_type => 'peptide' } ),
		unique_site_stats => get_site_stats( [ map { +{ %$_, weight => 1 } } @$records ], { data_type => 'peptide' } )
	};
	my $sites = $plugin->_get_weighted_translation_sites( $resources, 'allele_definitions' );
	is_deeply( $sites->[1]->{'counts'}, { A => 9, V => 1 }, 'Allele-weighted residue counts selected' );
	$sites = $plugin->_get_weighted_translation_sites( $resources, 'distinct_proteins' );
	is_deeply( $sites->[1]->{'counts'}, { A => 1, V => 1 }, 'Distinct protein residue counts selected' );
};
subtest 'Sequence definition protein landscape uses server-selected weighting' => sub {
	my $plugin = make_plugin();
	my $sites  = get_site_stats( [ { id => 'protein_1', sequence => 'MA' }, { id => 'protein_2', sequence => 'MV' } ],
		{ data_type => 'peptide' } );
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_protein_variation( 'test_locus', $sites, 'BIGSdb_12345', 'distinct_proteins' );
	}
	like( $html, qr/Protein\ variation\ landscape/x,                 'Protein variation landscape rendered' );
	like( $html, qr/Distinct\ proteins/x,                            'Correct analytical unit displayed' );
	like( $html, qr/Each\ distinct\ protein\ contributes\ equally/x, 'Correct weighting description' );
	unlike( $html, qr/class="variation_weighting"/x, 'Redundant local weighting dropdown not rendered' );
	like( $html, qr/variation_sequence_explorer/x, 'Sequence Explorer retained' );
	my ($json) = $html =~ m{<script\ type="application/json"\ class="variation_data">(.*?)</script>}sx;
	ok( defined $json, 'Landscape JSON rendered' );

	if ( defined $json ) {
		my $data = decode_json($json);
		is( $data->{'weighting'}, 'distinct_proteins', 'Selected weighting transmitted' );
		is( $data->{'operation'}, 'translate',         'Translation operation transmitted' );
		ok( !exists $data->{'unique_sites'}, 'No redundant second site statistics dataset' );
		is( $data->{'resource'}->{'job_id'}, 'BIGSdb_12345', 'Existing translation job retained' );
	}
};
subtest 'Isolate protein variation summary uses correct weighting labels' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $sites   = get_site_stats( [ { sequence => 'MA', weight => 2 } ], { data_type => 'peptide' } );
	my $summary = BIGSdb::SequenceAnalysis::get_alignment_summary( $sites, { data_type => 'peptide' } );
	my %labels  = (
		occurrences        => 'Allele occurrences',
		distinct_sequences => 'Distinct nucleotide sequences',
		distinct_proteins  => 'Distinct proteins'
	);
	foreach my $weighting ( sort keys %labels ) {
		my $html = q();
		{
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->_print_variation_summary(
				'test_locus',
				$summary,
				{
					isolate_dataset => 1,
					translation     => 1,
					weighting       => $weighting
				}
			);
		}
		like( $html, qr/\Q$labels{$weighting}\E/x, "Correct summary label for $weighting" );
	}
};
subtest 'Sequence definition translation detailed frequency downloads' => sub {
	my $plugin = make_plugin();
	$plugin->{'config'}->{'tmp_dir'} = tempdir( CLEANUP => 1 );
	foreach my $weighting (qw(allele_definitions distinct_proteins)) {
		my $sites = get_site_stats(
			[
				{
					sequence => 'MA',
					weight   => $weighting eq 'allele_definitions' ? 9 : 1
				},
				{ sequence => 'MV', weight => 1 }
			],
			{ data_type => 'peptide' }
		);
		my $html = q();
		my $file;
		{
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$file = $plugin->_print_detailed_residue_frequencies( $sites, 'peptide',
				$plugin->_get_weighting_label($weighting) );
		}
		like( $html, qr/Detailed\ residue\ frequency\ table/x, 'Detailed protein frequency table rendered' );
		ok( $file, 'Frequency download descriptor returned' );
		next if !$file;
		my $path = "$plugin->{'config'}->{'tmp_dir'}/$file->{'filename'}";
		open( my $fh, '<', $path ) or die $!;
		my @lines = <$fh>;
		close $fh;
		chomp @lines;
		is( scalar @lines, 2, 'Only polymorphic position exported' );
		my @columns = split /\t/x, $lines[0], -1;
		my @values  = split /\t/x, $lines[1], -1;
		my %row;
		@row{@columns} = @values;
		is( $row{'Position'}, 2, 'Correct alignment position' );
		cmp_ok( $row{'%A'}, '==', $weighting eq 'allele_definitions' ? 90 : 50, 'Correct weighted residue percentage' );
	}
};

sub make_isolate_protein_groups_table_resources {
	my ($plugin) = @_;
	my $resource = make_isolate_translation_inspection_resource();
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'sequence_allele_ids'} = {
		sequence_1 => [ '10', '2' ],
		sequence_2 => ['3'],
		sequence_3 => ['4']
	};
	return {
		protein_groups => $resource->{'records'},
		summary        => {
			sequence_occurrence_count => 6
		}
	};
}
subtest 'Isolate protein groups resolve compact allele provenance' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $resources = make_isolate_protein_groups_table_resources($plugin);
	my $rows;
	{
		no warnings qw(redefine once);
		local *BIGSdb::Plugins::LocusExplorer::_get_isolate_alignment_membership = sub {
			die 'Unexpected membership decoding';
		};
		$rows = $plugin->_get_isolate_protein_group_rows( $resources, 'test_locus', 'BIGSdb_12345' );
	}
	ok( $rows, 'Protein group rows constructed' );
	is_deeply( $rows->[0]->{'allele_ids'}, [ '2', '3', '10' ], 'Actual allele identifiers sorted numerically' );
	is_deeply( $rows->[1]->{'allele_ids'}, ['4'],              'Second protein allele membership resolved' );
	is( $rows->[0]->{'weight'}, 5, 'Original occurrence weight retained' );
	is_deeply(
		$resources->{'protein_groups'}->[0]->{'allele_ids'},
		[qw(sequence_1 sequence_2)],
		'Original protein group resource unchanged'
	);
};
subtest 'Protein group allele identifiers deduplicated and sorted lexically' => sub {
	my $plugin = make_versioned_isolate_plugin();
	my $group  = {
		id         => 'protein_1',
		sequence   => 'MKA',
		allele_ids => [qw(sequence_1 sequence_2)]
	};
	my $index = {
		sequence_1 => [ 'A2', 'A10' ],
		sequence_2 => [ 'A2', 'B1' ]
	};
	my $ids = $plugin->_resolve_isolate_protein_group_allele_ids( $group, $index, 0 );
	is_deeply( $ids, [qw(A10 A2 B1)], 'Distinct alphanumeric identifiers sorted lexically' );
};
subtest 'Isolate protein groups table rendered with occurrence counts' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $resources = make_isolate_protein_groups_table_resources($plugin);
	my $html      = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_protein_groups(
			$resources,
			'test_locus',
			{
				isolate_dataset    => 1,
				acquisition_job_id => 'BIGSdb_12345'
			}
		);
	}
	like( $html, qr/Protein\ groups\ \(2\)/x,        'Collapsible protein groups table rendered' );
	like( $html, qr/<th>Allele\ occurrences<\/th>/x, 'Occurrence count column' );
	like( $html, qr/<th>Distinct\ alleles<\/th>/x,   'Distinct allele count column' );
	like( $html, qr/data-group-id="protein_1"/x,     'Protein group links to Sequence Explorer' );
	like(
		$html,
		qr/<td>5<\/td><td>83\.33<\/td>\s*<td>3<\/td>/x,
		'Correct occurrence count, percentage and distinct allele count'
	);
	like( $html, qr/<td>2,\ 3,\ 10<\/td>/x, 'Actual allele identifiers displayed' );
	unlike( $html, qr/sequence_[0-9]+/x, 'Internal nucleotide group identifiers not displayed' );
	unlike( $html, qr/class="td[12]"/x,  'No manual row striping' );
};
subtest 'Isolate protein groups table independent of analytical weighting' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $resources = make_isolate_protein_groups_table_resources($plugin);
	my $expected;
	foreach my $weighting (qw(occurrences distinct_sequences distinct_proteins)) {
		$plugin->{'cgi'}->param( weighting => $weighting );
		my $html = q();
		{
			open( my $fh, '>', \$html ) or die $!;
			local *STDOUT = $fh;
			$plugin->_print_protein_groups(
				$resources,
				'test_locus',
				{
					isolate_dataset    => 1,
					acquisition_job_id => 'BIGSdb_12345'
				}
			);
		}
		$expected //= $html;
		is( $html, $expected, "Protein group representation unchanged for $weighting" );
	}
};
subtest 'Isolate protein groups support legacy acquisition resources' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $resources = make_isolate_protein_groups_table_resources($plugin);
	my $data      = $plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'};
	delete $data->{'sequence_allele_ids'};
	$data->{'membership'} = make_isolate_inspection_membership();
	my $rows = $plugin->_get_isolate_protein_group_rows( $resources, 'test_locus', 'BIGSdb_12345' );
	ok( $rows, 'Legacy membership resolved' );
	is_deeply(
		$rows->[0]->{'allele_ids'},
		[ '1', '2', '3' ],
		'Actual allele identifiers recovered from legacy membership'
	);
};
subtest 'Incomplete protein group allele provenance rejected' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $resources = make_isolate_protein_groups_table_resources($plugin);
	my $index =
	  $plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'sequence_allele_ids'};
	delete $index->{'sequence_2'};
	ok( !$plugin->_get_isolate_protein_group_rows( $resources, 'test_locus', 'BIGSdb_12345' ),
		'Incomplete allele provenance rejected' );
};
subtest 'Empty protein groups are not linked to Sequence Explorer' => sub {
	my $plugin    = make_versioned_isolate_plugin();
	my $resources = make_isolate_protein_groups_table_resources($plugin);
	$resources->{'protein_groups'}->[1]->{'sequence'} = q();
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_protein_groups(
			$resources,
			'test_locus',
			{
				isolate_dataset    => 1,
				acquisition_job_id => 'BIGSdb_12345'
			}
		);
	}
	like( $html, qr/<td>protein_2<\/td>/x, 'Empty protein group displayed' );
	unlike( $html, qr/data-group-id="protein_2"/x, 'No alignment link for empty protein' );
	like( $html, qr/data-group-id="protein_1"/x, 'Non-empty protein remains linked' );
};
subtest 'Sequence definition protein groups retain existing columns' => sub {
	my $plugin    = make_plugin();
	my $resources = {
		protein_groups => [
			{
				id         => 'protein_1',
				sequence   => 'MKA',
				weight     => 2,
				allele_ids => [ '1', '2' ]
			}
		],
		summary => {
			allele_count => 2
		}
	};
	my $html = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_protein_groups( $resources, 'test_locus' );
	}
	like( $html, qr/<th>Alleles<\/th>/x, 'Original allele count column' );
	unlike( $html, qr/<th>Allele\ occurrences<\/th>/x, 'No isolate occurrence column' );
	unlike( $html, qr/<th>Distinct\ alleles<\/th>/x,   'No redundant distinct allele column' );
	like( $html, qr/data-group-id="protein_1"/x, 'Sequence Explorer link retained' );
};
subtest 'Isolate protein membership respects allele identifier format' => sub {
	my $plugin     = make_versioned_isolate_plugin();
	my $resource   = make_isolate_translation_inspection_resource();
	my $membership = make_isolate_inspection_membership();
	foreach my $member ( @{ $membership->{'sequence_1'} } ) {
		$member->{'allele_id'} = '10'
		  if $member->{'allele_id'} eq '1';
	}
	$plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'membership'} =
	  $membership;
	my $q = $plugin->{'cgi'};
	$q->param( group_id        => 'protein_1' );
	$q->param( membership_type => 'alleles' );
	$q->param( limit           => 2 );
	$q->param( offset          => 0 );
	$plugin->{'datastore'}->{'allele_id_format'} = 'integer';
	my $result = $plugin->_get_isolate_group_membership($resource);
	is_deeply( $result->{'ids'}, [ '2', '3', '10' ], 'Integer allele identifiers sorted numerically' );
	my $page = $plugin->_get_isolate_group_members($resource);
	is_deeply( $page->{'ids'}, [ '2', '3' ], 'Numerical sorting applied before pagination' );
	$q->param( offset => 2 );
	$page = $plugin->_get_isolate_group_members($resource);
	is_deeply( $page->{'ids'}, ['10'], 'Correct final page' );
	$plugin->{'datastore'}->{'allele_id_format'} = 'text';
	$result = $plugin->_get_isolate_group_membership($resource);
	is_deeply( $result->{'ids'}, [ '10', '2', '3' ], 'Non-integer allele identifiers sorted lexically' );
};
subtest 'Analysis responses prohibit cache storage' => sub {
	my $plugin = make_plugin();
	my $q      = $plugin->{'cgi'};
	my %types  = (
		analysisStatus   => 'json',
		analysisResults  => 'no_header',
		sequenceWindow   => 'json',
		sequenceDownload => 'text'
	);
	foreach my $function ( sort keys %types ) {
		$q->param( function => $function );
		my $values = $plugin->get_initiation_values;
		is( $values->{'type'}, $types{$function}, "Correct response type for $function" );
		ok( $values->{'noCache'}, "Expiry header suppressed for $function" );
		ok( $values->{'noStore'}, "Cache storage prohibited for $function" );
	}
	$q->delete('function');
	my $values = $plugin->get_initiation_values;
	ok( $values->{'noCache'}, 'Normal page expiry suppressed' );
	ok( $values->{'noStore'}, 'Normal page cache storage prohibited' );
};
subtest 'Malformed acquisition metadata rejected' => sub {
	foreach my $metadata ( undef, [], 'invalid' ) {
		my ( $plugin, $job_id ) = make_acquisition_plugin('finished');
		$plugin->{'jobManager'}->{'data'}->{$job_id}->{'dataset_metadata'} = $metadata;
		my $task = $plugin->_get_authorised_acquisition_job($job_id);
		ok( $task,                                                 'Acquisition job authorised' );
		ok( !$plugin->_get_acquisition_metadata( $job_id, $task ), 'Malformed acquisition metadata rejected' );
	}
};
subtest 'Sequence job authorisation requires job manager' => sub {
	my $plugin = make_plugin();
	delete $plugin->{'jobManager'};
	foreach my $module (qw(SequenceAlignment SequenceAcquisition)) {
		ok( !$plugin->_get_authorised_sequence_job( 'BIGSdb_12345', $module ),
			"Unavailable job manager handled for $module" );
	}
};
subtest 'Variation summary explanatory text rendered once' => sub {
	my $plugin  = make_versioned_isolate_plugin();
	my $sites   = get_site_stats( [ { sequence => 'ACGT', weight => 2 } ], { data_type => 'DNA' } );
	my $summary = BIGSdb::SequenceAnalysis::get_alignment_summary( $sites, { data_type => 'DNA' } );
	my $html    = q();
	{
		open( my $fh, '>', \$html ) or die $!;
		local *STDOUT = $fh;
		$plugin->_print_variation_summary(
			'test_locus',
			$summary,
			{
				isolate_dataset => 1,
				weighting       => 'occurrences'
			}
		);
	}
	my $count = () = $html =~ /Position\ categories\ may\ overlap/gx;
	is( $count, 1, 'Explanatory text rendered once' );
	$count = () = $html =~ /Mean\ statistics\ exclude/gx;
	is( $count, 1, 'Mean statistics explanation rendered once' );
};
subtest 'Alignment input limits reported before submission' => sub {
	my $plugin = make_plugin();
	$plugin->{'config'}->{'sequence_alignment_max_sequences'} = 2;
	$plugin->{'config'}->{'sequence_alignment_max_residues'}  = 10;
	my $records = [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'ACGT' } ];
	ok( !defined $plugin->_get_alignment_limit_error($records), 'Dataset within both limits accepted' );
	push @$records, { id => '3', sequence => 'ACGT' };
	like(
		$plugin->_get_alignment_limit_error($records),
		qr/contains\ 3\ sequences.*maximum\ permitted.*2/x,
		'Sequence count limit reported'
	);
	pop @$records;
	$records->[0]->{'sequence'} = 'ACGTACGT';
	like(
		$plugin->_get_alignment_limit_error($records),
		qr/contain\ 12\ residues.*maximum\ permitted.*10/x,
		'Total residue limit reported'
	);
	$records->[0]->{'sequence'} = 'ACGTAC';
	ok( !defined $plugin->_get_alignment_limit_error($records), 'Dataset exactly at residue limit accepted' );
};
subtest 'Alignment input limits ignore occurrence multiplicity' => sub {
	my $plugin = make_plugin();
	$plugin->{'config'}->{'sequence_alignment_max_sequences'} = 2;
	$plugin->{'config'}->{'sequence_alignment_max_residues'}  = 10;
	my $records =
	  [ { id => '1', sequence => 'ACGT', weight => 100_000 }, { id => '2', sequence => 'ACGT', weight => 200_000 } ];
	ok(
		!defined $plugin->_get_alignment_limit_error($records),
		'Occurrence weights do not contribute to alignment input size'
	);
};
done_testing;
