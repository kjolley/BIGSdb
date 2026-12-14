#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use Storable                 qw(dclone);
use BIGSdb::SequenceAnalysis qw(get_codon_usage);

sub codons_by_name {
	my ($stats) = @_;
	return { map { $_->{'codon'} => $_ } @{ $stats->{'codons'} } };
}
subtest 'Occurrence-weighted codon usage' => sub {
	my $records  = [ { sequence => 'AAAGCT', weight => 9 }, { sequence => 'AAGGCC', weight => 1 } ];
	my $original = dclone($records);
	my $stats    = get_codon_usage($records);
	my $codons   = codons_by_name($stats);
	is( $stats->{'record_count'},          2,   'Two distinct records' );
	is( $stats->{'sequence_count'},        10,  'Ten occurrences' );
	is( $stats->{'complete_codon_count'},  20,  'Twenty complete codons' );
	is( $stats->{'valid_codon_count'},     20,  'Twenty valid codons' );
	is( $stats->{'ambiguous_codon_count'}, 0,   'No ambiguous codons' );
	is( scalar @{ $stats->{'codons'} },    64,  'All codons represented' );
	is( $codons->{'AAA'}->{'count'},       9,   'Weighted AAA count' );
	is( $codons->{'AAG'}->{'count'},       1,   'Weighted AAG count' );
	is( $codons->{'GCT'}->{'count'},       9,   'Weighted GCT count' );
	is( $codons->{'GCC'}->{'count'},       1,   'Weighted GCC count' );
	is( $codons->{'AAA'}->{'amino_acid'},  'K', 'Lysine' );
	is( $codons->{'AAA'}->{'fraction'},    0.9, 'Synonymous fraction' );
	is( $codons->{'AAA'}->{'frequency'},   450, 'Frequency per thousand' );
	is( $codons->{'AAA'}->{'rscu'},        1.8, 'Lysine RSCU' );
	is( $codons->{'GCT'}->{'rscu'},        3.6, 'Alanine RSCU' );
	is( $codons->{'GCA'}->{'rscu'},        0,   'Unused synonymous codon' );
	ok( !defined $codons->{'TTT'}->{'rscu'}, 'RSCU undefined for absent amino acid' );
	is_deeply( $records, $original, 'Input records unchanged' );
};
subtest 'Distinct sequence weighting' => sub {
	my $stats  = get_codon_usage( [ { sequence => 'AAAGCT' }, { sequence => 'AAGGCC' } ] );
	my $codons = codons_by_name($stats);
	is( $stats->{'sequence_count'},      2,   'Two equally weighted sequences' );
	is( $stats->{'valid_codon_count'},   4,   'Four codons' );
	is( $codons->{'AAA'}->{'fraction'},  0.5, 'Equal lysine codon usage' );
	is( $codons->{'AAA'}->{'rscu'},      1,   'Equal synonymous usage' );
	is( $codons->{'AAA'}->{'frequency'}, 250, 'Unweighted frequency' );
};
subtest 'Weighted positional GC content' => sub {
	my $stats = get_codon_usage( [ { sequence => 'GCA', weight => 3 }, { sequence => 'AAT', weight => 1 } ] );
	is( $stats->{'gc1_proportion'},         0.75, 'GC1' );
	is( $stats->{'gc2_proportion'},         0.75, 'GC2' );
	is( $stats->{'gc3_proportion'},         0,    'GC3' );
	is( $stats->{'gc_proportion'},          0.5,  'Aggregate GC content' );
	is( $stats->{'valid_nucleotide_count'}, 12,   'Weighted valid bases' );
	is( $stats->{'gc_nucleotide_count'},    6,    'Weighted GC bases' );
};
subtest 'Ambiguous and incomplete codons' => sub {
	my $stats  = get_codon_usage( [ { sequence => 'GCNAAAAT', weight => 3 } ] );
	my $codons = codons_by_name($stats);
	is( $stats->{'complete_codon_count'},        6,    'Complete codons counted' );
	is( $stats->{'valid_codon_count'},           3,    'Only AAA is unambiguous' );
	is( $stats->{'ambiguous_codon_count'},       3,    'GCN excluded from usage' );
	is( $stats->{'incomplete_sequence_count'},   3,    'Weighted incomplete sequences' );
	is( $stats->{'incomplete_nucleotide_count'}, 6,    'Weighted trailing bases' );
	is( $stats->{'valid_nucleotide_count'},      15,   'Valid bases in ambiguous codons retained' );
	is( $stats->{'gc_nucleotide_count'},         6,    'GC bases retained' );
	is( $stats->{'gc_proportion'},               0.4,  'GC excludes ambiguous bases' );
	is( $stats->{'gc1_proportion'},              0.5,  'GC1' );
	is( $stats->{'gc2_proportion'},              0.5,  'GC2' );
	is( $stats->{'gc3_proportion'},              0,    'GC3' );
	is( $codons->{'AAA'}->{'frequency'},         1000, 'Frequency excludes ambiguous codons' );
};
subtest 'All six reading frames' => sub {
	my @cases = (
		[ 1, 'ATG',   'ATG' ],
		[ 2, 'AATG',  'ATG' ],
		[ 3, 'AAATG', 'ATG' ],
		[ 4, 'CAT',   'ATG' ],
		[ 5, 'CATT',  'ATG' ],
		[ 6, 'CATTT', 'ATG' ]
	);
	foreach my $case (@cases) {
		my ( $orf, $sequence, $expected ) = @$case;
		my $stats = get_codon_usage( [ { sequence => $sequence } ], { orf => $orf } );
		is( $stats->{'orf'}, $orf, "ORF $orf retained" );
		is_deeply( $stats->{'counts'}, { $expected => 1 }, "Correct codon in ORF $orf" );
	}
};
subtest 'Genetic code determines synonymous groups' => sub {
	my $records     = [ { sequence => 'TGATGG' } ];
	my $standard    = codons_by_name( get_codon_usage($records) );
	my $alternative = codons_by_name( get_codon_usage( $records, { translation_table => 4 } ) );
	is( $standard->{'TGA'}->{'amino_acid'},    '*', 'TGA is stop under code 11' );
	is( $standard->{'TGG'}->{'amino_acid'},    'W', 'TGG is tryptophan' );
	is( $standard->{'TGA'}->{'rscu'},          3,   'Three synonymous stop codons' );
	is( $standard->{'TGG'}->{'rscu'},          1,   'Single tryptophan codon' );
	is( $alternative->{'TGA'}->{'amino_acid'}, 'W', 'TGA encodes tryptophan under code 4' );
	is( $alternative->{'TGA'}->{'fraction'},   0.5, 'Two tryptophan codons' );
	is( $alternative->{'TGA'}->{'rscu'},       1,   'Equal tryptophan codon usage' );
	is( $alternative->{'TGG'}->{'rscu'},       1,   'Equal tryptophan codon usage' );
};
subtest 'Terminal and internal stop codons retained' => sub {
	my $stats  = get_codon_usage( [ { sequence => 'ATGTAAATGTAG' } ] );
	my $codons = codons_by_name($stats);
	is( $stats->{'valid_codon_count'}, 4, 'All complete codons counted' );
	is( $codons->{'TAA'}->{'count'},   1, 'Internal stop retained' );
	is( $codons->{'TAG'}->{'count'},   1, 'Terminal stop retained' );
};
subtest 'Lowercase nucleotide sequences' => sub {
	my $stats = get_codon_usage( [ { sequence => 'atggcc' } ] );
	is_deeply( $stats->{'counts'}, { ATG => 1, GCC => 1 }, 'Sequence normalised to uppercase' );
};
subtest 'Empty and entirely ambiguous sequences' => sub {
	foreach my $records ( [], [ { sequence => q() } ], [ { sequence => 'NNN' } ], [ { sequence => 'A' } ] ) {
		my $stats  = get_codon_usage($records);
		my $codons = codons_by_name($stats);
		is( $stats->{'valid_codon_count'},  0,  'No valid codons' );
		is( scalar @{ $stats->{'codons'} }, 64, 'All codon definitions retained' );
		ok( !defined $stats->{'gc_proportion'},       'GC undefined' );
		ok( !defined $codons->{'AAA'}->{'frequency'}, 'Frequency undefined' );
		ok( !defined $codons->{'AAA'}->{'rscu'},      'RSCU undefined' );
	}
};
subtest 'Invalid codon usage requests rejected' => sub {
	foreach my $orf ( 0, 7, 'invalid' ) {
		ok(
			!eval {
				get_codon_usage( [ { sequence => 'ATG' } ], { orf => $orf } );
				1;
			},
			'Invalid reading frame rejected'
		);
	}
	foreach my $sequence ( 'AT-', 'AT*', 'ATX' ) {
		ok(
			!eval {
				get_codon_usage( [ { sequence => $sequence } ] );
				1;
			},
			'Invalid nucleotide sequence rejected'
		);
	}
	ok(
		!eval {
			get_codon_usage( [ { sequence => 'ATG', weight => 0 } ] );
			1;
		},
		'Invalid weight rejected'
	);
	ok(
		!eval {
			get_codon_usage( [ { sequence => 'ATG' } ], { translation_table => 0 } );
			1;
		},
		'Invalid genetic code rejected'
	);
};
subtest 'Frequency and synonymous usage totals' => sub {
	my $stats =
	  get_codon_usage( [ { sequence => 'AAAGCTTGA', weight => 9 }, { sequence => 'AAGGCCTAA', weight => 1 } ] );
	my $frequency = 0;
	my %fractions;
	foreach my $row ( @{ $stats->{'codons'} } ) {
		$frequency += $row->{'frequency'};
		next if !defined $row->{'fraction'};
		$fractions{ $row->{'amino_acid'} } +=
		  $row->{'fraction'};
	}
	cmp_ok( abs( $frequency - 1000 ), '<', 1e-10, 'Codon frequencies sum to 1000' );
	foreach my $amino_acid ( sort keys %fractions ) {
		cmp_ok( abs( $fractions{$amino_acid} - 1 ), '<', 1e-10, "Synonymous fractions sum to one for $amino_acid" );
	}
};
done_testing;
