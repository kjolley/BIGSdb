#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use BIGSdb::IsolateSequenceDataset;
{

	package TestLocus;

	sub get_allele_sequence {
		my ( $self, $id ) = @_;
		$self->{'calls'}->{$id}++;
		return \$self->{'sequences'}->{$id};
	}
}
{

	package TestDatastore;

	sub run_query {
		my ( $self, $qry, $values ) = @_;
		if ( $qry =~ /\ASELECT\ COUNT\(DISTINCT\ id\)\ FROM\ isolates\ WHERE\ id\ IN\ /x ) {
			$self->{'visibility_count_queries'}++;
			my $ids;
			if ( $qry =~ /IN\ \(\?/x ) {
				$ids = $values;
			} elsif ( $qry =~ /IN\ \(SELECT\ value\ FROM\ temp_isolate_selection\)/x ) {
				$ids = $self->{'selected_ids'};
			} else {
				die "Unexpected visibility count query: $qry";
			}
			my %available = map { $_ => 1 } @{ $self->{'isolates'} };
			return scalar grep { $available{$_} } @$ids;
		}
		if ( $qry =~ /\ASELECT\ DISTINCT\ id\ FROM\ isolates\ WHERE\ id\ IN\ /x ) {
			$self->{'visibility_queries'}++;
			my $ids;
			if ( $qry =~ /IN\ \(\?/x ) {
				$ids = $values;
				$self->{'visibility_params'} = [@$values];
			} elsif ( $qry =~ /IN\ \(SELECT\ value\ FROM\ temp_isolate_selection\)/x ) {
				$ids = $self->{'selected_ids'};
			} else {
				die "Unexpected visibility query: $qry";
			}
			my %available = map { $_ => 1 } @{ $self->{'isolates'} };
			return [ grep { $available{$_} } @$ids ];
		}
		if ( $qry =~ /isolate_id\ IN\ \(\?/x ) {
			my ( undef, @ids ) = @$values;
			$self->{'selected_ids'} = \@ids;
		}
		if ( $qry =~ /FROM\ allele_designations/x ) {
			return $self->_get_designation_rows;
		}
		if ( $qry =~ /FROM\ allele_sequences/x ) {
			return $self->_get_tag_rows($qry);
		}
		if ( $qry =~
/\ASELECT\ COUNT\((?:DISTINCT\ )?v\.id\)\ FROM\ isolates\ v\ JOIN\ temp_isolate_selection\ t\ ON\ v\.id=t\.value\z/x
		  )
		{
			$self->{'visibility_count_queries'}++;
			my %available = map { $_ => 1 } @{ $self->{'isolates'} };
			return scalar grep { $available{$_} } @{ $self->{'selected_ids'} };
		}
		if ( $qry eq 'SELECT DISTINCT v.id FROM isolates v JOIN temp_isolate_selection t ON v.id=t.value' ) {
			$self->{'visibility_queries'}++;
			my %available = map { $_ => 1 } @{ $self->{'isolates'} };
			return [ grep { $available{$_} } @{ $self->{'selected_ids'} } ];
		}
		die "Unexpected query: $qry";
	}

	sub create_temp_list_table_from_array {
		my ( $self, $type, $ids ) = @_;
		$self->{'temp_table_calls'}++;
		$self->{'selected_ids'} = [@$ids];
		return 'temp_isolate_selection';
	}

	sub get_locus_info {
		my ($self) = @_;
		return { data_type => $self->{'data_type'} // 'DNA' };
	}

	sub get_locus {
		my ($self) = @_;
		return $self->{'locus'};
	}

	sub _get_designation_rows {
		my ($self) = @_;
		$self->{'designation_queries'}++;
		my @rows;
		foreach my $id ( @{ $self->{'selected_ids'} } ) {
			my $allele_ids = $self->{'designations'}->{$id} // [];
			my %seen;
			foreach my $allele_id ( sort @$allele_ids ) {
				next if $seen{$allele_id}++;
				next if grep { $_ eq $allele_id } qw(0 N P);
				push @rows, [ $id, $allele_id ];
			}
		}
		return \@rows;
	}

	sub _get_tag_rows {
		my ( $self, $qry ) = @_;
		$self->{'tag_queries'}++;
		my $exclude = $qry =~ /AND\ complete/x;
		my @rows;
		foreach my $id ( @{ $self->{'selected_ids'} } ) {
			my $tags = $self->{'tags'}->{$id} // [];
			foreach my $tag ( sort { $a->{'id'} <=> $b->{'id'} } @$tags ) {
				next if $exclude && !$tag->{'complete'};
				push @rows, { %$tag, isolate_id => $id };
			}
		}
		return \@rows;
	}

	sub do {
		my ( $self, $qry ) = @_;
		if ( $qry =~ /\AANALYZE\ /x ) {
			$self->{'analyze_calls'}++;
			return 1;
		}
		if ( $qry =~ /\ADROP\ TABLE/x ) {
			$self->{'drop_calls'}++;
			delete $self->{'selected_ids'};
			return 1;
		}
		die "Unexpected statement: $qry";
	}
}

sub make_provider {
	my $locus = bless {
		sequences => {
			1 => 'ATGAAA',
			2 => 'ATGGAA'
		},
		calls => {}
	  },
	  'TestLocus';
	my $datastore = bless {
		isolates     => [ 1, 2, 3, 4 ],
		locus        => $locus,
		designations => {
			1 => ['1'],
			2 => ['1'],
			3 => [ '0', 'N', 'P' ]
		},
		tags => {
			1 => [
				{
					id        => 101,
					seqbin_id => 1001,
					start_pos => 1,
					end_pos   => 6,
					complete  => 1,
					reverse   => 0
				}
			],
			3 => [
				{
					id        => 102,
					seqbin_id => 1002,
					start_pos => 1,
					end_pos   => 6,
					complete  => 1,
					reverse   => 0
				},
				{
					id        => 103,
					seqbin_id => 1003,
					start_pos => 1,
					end_pos   => 6,
					complete  => 0,
					reverse   => 0
				}
			]
		}
	  },
	  'TestDatastore';

	my $provider = BIGSdb::IsolateSequenceDataset->new(
		{
			db            => $datastore,
			datastore     => $datastore,
			view          => 'isolates'
		}
	);
	return ( $provider, $datastore );
}
subtest 'Acquire designated sequences only' => sub {
	my ( $provider, $datastore ) = make_provider();

	my $dataset = $provider->get_dataset(
		'test_locus',
		[ 1, 2, 3, 4 ]
	);

	is_deeply(
		$dataset->{'counts'},
		{
			isolate_count        => 2,
			sequence_occurrences => 2,
			distinct_sequences   => 1
		},
		'Only eligible designated sequences represented'
	);

	is( $dataset->{'selected_isolate_count'}, 4, 'All selected isolates counted' );
	is( $dataset->{'excluded_isolate_count'}, 2, 'Isolates without sequences excluded' );
	is( $dataset->{'records'}->[0]->{'weight'}, 2, 'Occurrence weight retained' );
	is( $datastore->{'designation_queries'}, 1, 'Single bulk designation query' );
	is( $datastore->{'locus'}->{'calls'}->{'1'}, 1, 'Allele sequence retrieved once' );

	is_deeply(
		$dataset->{'membership'}->{'sequence_1'},
		[
			{ id => '1:allele:1', isolate_id => 1, allele_id => '1' },
			{ id => '2:allele:1', isolate_id => 2, allele_id => '1' }
		],
		'Isolate and allele provenance retained'
	);
};

subtest 'Multiple distinct designations per isolate' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'designations'}->{1} = [qw(1 1 2)];

	my $dataset = $provider->get_dataset( 'test_locus', [1] );

	is( $dataset->{'counts'}->{'isolate_count'}, 1, 'One represented isolate' );
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 2, 'Two distinct designations' );
	is( $dataset->{'counts'}->{'distinct_sequences'}, 2, 'Two distinct sequences' );
};

subtest 'Different allele identifiers with identical sequences' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'designations'}->{1} = [qw(1 2)];
	$datastore->{'locus'}->{'sequences'}->{'2'} = 'ATGAAA';

	my $dataset = $provider->get_dataset( 'test_locus', [1] );

	is( $dataset->{'counts'}->{'isolate_count'}, 1, 'One represented isolate' );
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 2, 'Two allele occurrences' );
	is( $dataset->{'counts'}->{'distinct_sequences'}, 1, 'Identical sequences grouped' );
	is( $dataset->{'records'}->[0]->{'weight'}, 2, 'Both occurrences retained' );

	is_deeply(
		[ map { $_->{'allele_id'} } @{ $dataset->{'membership'}->{'sequence_1'} } ],
		[ '1', '2' ],
		'Both allele identifiers retained'
	);
};

subtest 'Reserved designations excluded' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'designations'}->{1} = [qw(0 N P)];

	my $dataset = $provider->get_dataset( 'test_locus', [1] );

	is_deeply( $dataset->{'records'}, [], 'No eligible sequences' );
	is( $dataset->{'excluded_isolate_count'}, 1, 'Isolate excluded' );
	is_deeply( $datastore->{'locus'}->{'calls'}, {}, 'Reserved sequences not requested' );
};

subtest 'Unavailable allele sequences excluded' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'designations'}->{1} = [qw(999)];
	$datastore->{'designations'}->{2} = [qw(999)];

	my $dataset = $provider->get_dataset( 'test_locus', [ 1, 2 ] );

	is_deeply( $dataset->{'records'}, [], 'Unavailable sequences excluded' );
	is( $dataset->{'excluded_isolate_count'}, 2, 'Both isolates excluded' );
	is( $datastore->{'locus'}->{'calls'}->{'999'}, 1, 'Unavailable sequence cached' );
};

subtest 'Peptide designation acquisition' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'data_type'} = 'peptide';
	$datastore->{'locus'}->{'sequences'}->{'1'} = 'MKA';

	my $dataset = $provider->get_dataset( 'test_locus', [ 1, 2 ] );

	is( $dataset->{'data_type'}, 'peptide', 'Peptide data type retained' );
	is( $dataset->{'records'}->[0]->{'sequence'}, 'MKA', 'Peptide sequence retained' );
	is( $dataset->{'records'}->[0]->{'weight'}, 2, 'Peptide occurrence weight retained' );
};

subtest 'Empty isolate dataset' => sub {
	my ( $provider, $datastore ) = make_provider();

	my $dataset = $provider->get_dataset( 'test_locus', [] );

	is_deeply( $dataset->{'records'}, [], 'Empty sequence dataset' );
	is_deeply( $dataset->{'membership'}, {}, 'Empty membership' );
	is( $dataset->{'selected_isolate_count'}, 0, 'No selected isolates' );
	is( $datastore->{'designation_queries'} // 0, 0, 'No designation retrieval' );
};

subtest 'Bulk acquisition for large isolate selection' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'isolates'} = [ 1 .. 10_000 ];
	$datastore->{'designations'} = {
		map { $_ => ['1'] } 1 .. 10_000
	};

	my $dataset = $provider->get_dataset(
		'test_locus',
		[ 1 .. 10_000 ]
	);

	is( $datastore->{'designation_queries'}, 1, 'Single bulk designation query' );
	is( $datastore->{'locus'}->{'calls'}->{'1'}, 1, 'Allele retrieved once' );
	is( $dataset->{'counts'}->{'isolate_count'}, 10_000, 'All isolates represented' );
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 10_000, 'All occurrences retained' );
	is( $dataset->{'counts'}->{'distinct_sequences'}, 1, 'Identical sequences grouped' );
	is( $datastore->{'temp_table_calls'}, 2, 'Validation and designation tables created' );
	is( $datastore->{'drop_calls'}, 2, 'Both temporary tables removed' );
};
subtest 'Reject inaccessible isolates' => sub {
	my ( $provider, $datastore, $contig_manager ) = make_provider();
	my $dataset = $provider->get_dataset( 'test_locus', [ 1, 999 ], {} );
	ok( $dataset->{'error'}, 'Inaccessible isolate rejected' );
};
subtest 'Deduplicate isolate selection' => sub {
	my ($provider) = make_provider();
	my $dataset = $provider->get_dataset( 'test_locus', [ 1, 1, 2 ], {} );
	is( $dataset->{'selected_isolate_count'},           2, 'Duplicate isolate identifiers removed' );
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 2, 'Duplicate selection does not inflate weights' );
};
subtest 'Do not mix peptide and nucleotide sequences' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'data_type'} = 'peptide';
	$datastore->{'locus'}->{'sequences'}->{'1'} = 'MKA';
	my $dataset = $provider->get_dataset( 'test_locus', [ 1, 3 ], { source => 'seqbin' } );
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 1, 'Only designated peptide sequence included' );
	is( $datastore->{'tag_queries'} // 0,               0, 'Tag metadata not retrieved for peptide loci' );
};
subtest 'Bulk query count independent of isolate count' => sub {
	my ( $provider, $datastore ) = make_provider();
	my @ids = 1 .. 10_000;
	$datastore->{'isolates'} = \@ids;
	foreach my $id (@ids) {
		$datastore->{'designations'}->{$id} = ['1'];
	}
	my $dataset = $provider->get_dataset( 'test_locus', \@ids, {} );
	is( $datastore->{'designation_queries'},            1,      'One designation query for 10,000 isolates' );
	is( $datastore->{'locus'}->{'calls'}->{'1'},        1,      'External allele retrieved once' );
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 10_000, 'All sequence occurrences retained' );
	is( $dataset->{'counts'}->{'distinct_sequences'},   1,      'Identical sequences grouped' );
	ok( !exists $datastore->{'selected_ids'}, 'Temporary selection table removed' );
};
subtest 'Targeted isolate visibility validation' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'isolates'} = [ 1 .. 100_000 ];
	my $result = $provider->validate_isolate_ids( [ 10, 2, 10, 100_001 ] );
	is_deeply( $result->{'valid'},   [ 2, 10 ], 'Visible identifiers deduplicated and sorted' );
	is_deeply( $result->{'invalid'}, [100_001], 'Unavailable identifier rejected' );
	is_deeply(
		$datastore->{'visibility_params'},
		[ 10, 2, 100_001 ],
		'Only requested identifiers passed to visibility query'
	);
	is( $datastore->{'visibility_queries'},    1, 'Single visibility query' );
	is( $datastore->{'temp_table_calls'} // 0, 0, 'No temporary table required' );
};
subtest 'Malformed isolate identifiers' => sub {
	my ( $provider, $datastore ) = make_provider();
	my @invalid = ( 'abc', '01', '0', '-1', '1.5', '1e2', '2147483648', '999999999999999999999', '1 OR 1=1' );
	my $result  = $provider->validate_isolate_ids( [ 1, @invalid, 'abc' ] );
	is_deeply( $result->{'valid'},                [1],       'Valid identifier retained' );
	is_deeply( $result->{'invalid'},              \@invalid, 'Malformed identifiers rejected and deduplicated' );
	is_deeply( $datastore->{'visibility_params'}, [1],       'Malformed identifiers never passed to PostgreSQL' );
};
subtest 'Empty isolate visibility selection' => sub {
	my ( $provider, $datastore ) = make_provider();
	is_deeply( $provider->validate_isolate_ids( [] ), { valid => [], invalid => [] }, 'Empty selection remains empty' );
	is( $datastore->{'visibility_queries'} // 0, 0, 'No visibility query' );
	is( $datastore->{'temp_table_calls'}   // 0, 0, 'No temporary table' );
};
subtest 'Entirely malformed isolate selection' => sub {
	my ( $provider, $datastore ) = make_provider();
	is_deeply(
		$provider->validate_isolate_ids( [ 'abc', '-1' ] ),
		{ valid => [], invalid => [ 'abc', '-1' ] },
		'All malformed identifiers rejected'
	);
	is( $datastore->{'visibility_queries'} // 0, 0, 'No visibility query' );
};
subtest 'Visibility validation below temporary table threshold' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'isolates'} = [ 1 .. 999 ];
	my $result = $provider->validate_isolate_ids( [ 1 .. 999 ] );
	is( scalar @{ $result->{'valid'} }, 999, 'All requested isolates visible' );
	is_deeply( $result->{'invalid'}, [], 'No unavailable isolates' );
	is( $datastore->{'visibility_queries'},            1,   'Single visibility query' );
	is( $datastore->{'temp_table_calls'} // 0,         0,   'IN clause used for 999 identifiers' );
	is( scalar @{ $datastore->{'visibility_params'} }, 999, 'All identifiers passed as parameters' );
};
subtest 'Visibility validation at temporary table threshold' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'isolates'} = [ 1 .. 999 ];
	my $result = $provider->validate_isolate_ids( [ 1 .. 1000 ] );
	is( scalar @{ $result->{'valid'} }, 999, 'Visible identifiers retained' );
	is_deeply( $result->{'invalid'}, [1000], 'Unavailable identifier rejected' );
	is( $datastore->{'visibility_queries'}, 1, 'Single visibility query' );
	is( $datastore->{'temp_table_calls'},   1, 'Temporary table used for 1000 identifiers' );
	is( $datastore->{'analyze_calls'},      1, 'Temporary table analysed' );
	is( $datastore->{'drop_calls'},         1, 'Temporary table removed' );
	ok( !exists $datastore->{'selected_ids'}, 'No temporary selection remains' );
};
subtest 'Acquisition rejects unavailable isolates' => sub {
	my ( $provider, $datastore, $contig_manager ) = make_provider();
	my $dataset = $provider->get_dataset( 'test_locus', [ 1, 999 ], { source => 'designation' } );
	ok( $dataset->{'error'}, 'Unavailable isolate causes acquisition failure' );
	is( $datastore->{'designation_queries'} // 0, 0, 'No designation retrieval' );
};
subtest 'Large selection validation and acquisition' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'isolates'} = [ 1 .. 1000 ];
	my $dataset = $provider->get_dataset( 'test_locus', [ 1 .. 1000 ], { source => 'designation' } );
	ok( !$dataset->{'error'}, 'Large selection acquired successfully' );
	is( $dataset->{'selected_isolate_count'}, 1000, 'Selection count retained' );
	is( $datastore->{'visibility_queries'},   1,    'Single visibility query' );
	is( $datastore->{'temp_table_calls'},     2,    'Separate validation and acquisition tables' );
	is( $datastore->{'analyze_calls'},        2,    'Both temporary tables analysed' );
	is( $datastore->{'drop_calls'},           2,    'Both temporary tables removed' );
	ok( !exists $datastore->{'selected_ids'}, 'No temporary selection remains' );
};
subtest 'Boolean isolate visibility validation' => sub {
	my ( $provider, $datastore ) = make_provider();
	ok( $provider->all_isolates_visible( [ 1,  2 ] ),   'All selected isolates visible' );
	ok( !$provider->all_isolates_visible( [ 1, 999 ] ), 'Unavailable isolate rejected' );
	is( $datastore->{'visibility_count_queries'}, 2, 'Scalar count queries used' );
	is( $datastore->{'visibility_queries'} // 0,  0, 'No identifier lists retrieved' );
};
subtest 'Invalid persisted isolate selections rejected' => sub {
	my ( $provider, $datastore ) = make_provider();
	foreach my $ids ( undef, [], [ 1, 1 ], [ 1, undef ], [ 1, 'abc' ], [ 1, '01' ], [ 1, '2147483648' ] ) {
		ok( !$provider->all_isolates_visible($ids), 'Invalid persisted selection rejected' );
	}
	is( $datastore->{'visibility_count_queries'} // 0, 0, 'No database queries for invalid selections' );
};
subtest 'Large selection Boolean visibility validation' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'isolates'} = [ 1 .. 100_000 ];
	ok( $provider->all_isolates_visible( [ 1 .. 100_000 ] ), 'Large selection fully accessible' );
	is( $datastore->{'visibility_count_queries'}, 1, 'Single scalar count query' );
	is( $datastore->{'visibility_queries'} // 0,  0, 'No identifier list retrieved' );
	is( $datastore->{'temp_table_calls'},         1, 'Temporary table created' );
	is( $datastore->{'analyze_calls'},            1, 'Temporary table analysed' );
	is( $datastore->{'drop_calls'},               1, 'Temporary table removed' );
	ok( !exists $datastore->{'selected_ids'}, 'No temporary selection remains' );
};
subtest 'Large selection with inaccessible isolate' => sub {
	my ( $provider, $datastore ) = make_provider();
	$datastore->{'isolates'} = [ 1 .. 99_999 ];
	ok(
		!$provider->all_isolates_visible( [ 1 .. 100_000 ] ),
		'Single inaccessible isolate invalidates large selection'
	);
	is( $datastore->{'visibility_count_queries'}, 1, 'Single scalar count query' );
	is( $datastore->{'drop_calls'},               1, 'Temporary table removed' );
};
done_testing;
