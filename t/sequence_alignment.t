#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use File::Temp                qw(tempdir);
use BIGSdb::SequenceAlignment qw(write_fasta read_fasta align_sequences validate_alignment align_protein_sequences);
my $dir    = tempdir( CLEANUP => 1 );
my $input  = [ { id => 'a', sequence => 'ACGT', weight => 2 }, { id => 'b', sequence => 'AGT' } ];
my $output = [ { id => 'b', sequence => 'a-gt' }, { id => 'a', sequence => 'ACGT' } ];
is_deeply(
	validate_alignment( $input, $output ),
	[ $input->[0], { id => 'b', sequence => 'a-gt' } ],
	'Reordering and case'
);

foreach my $bad (
	[],
	[ @$output,     $output->[0] ],
	[ $output->[0], $output->[0] ],
	[ $output->[0], { id => 'c', sequence => 'ACGT' } ],
	[ $output->[0], { id => 'a', sequence => 'ACGA' } ],
	[ $output->[0], { id => 'a', sequence => 'ACGTT' } ]
  )
{
	ok( !eval { validate_alignment( $input, $bad ); 1 }, 'Reject invalid alignment' );
}
write_fasta( "$dir/test.fa", $input );
is_deeply(
	read_fasta("$dir/test.fa"),
	[ map { { id => $_->{'id'}, sequence => $_->{'sequence'} } } @$input ],
	'FASTA round trip'
);
is_deeply( align_sequences( [ $input->[0] ] ), [ $input->[0] ], 'Single sequence' );
is_deeply( align_sequences( [] ),              [],              'Empty input' );
ok( !eval { align_sequences( $input, { tmp_dir => $dir } ); 1 }, 'Missing aligner' );
my $mock = "$dir/mock";
open( my $fh, '>', $mock ) or die $!;
print {$fh} "#!$^X\nprint qq(>seq2\\nA-GT\\n>seq1\\nACGT\\n);\n";
close $fh or die $!;
chmod 0700, $mock or die $!;
is_deeply(
	align_sequences( $input, { mafft_path => $mock, tmp_dir => $dir } ),
	[ $input->[0], { id => 'b', sequence => 'A-GT' } ],
	'Mock MAFFT'
);
open( $fh, '>', $mock ) or die $!;
print {$fh} "#!$^X\nexit 2;\n";
close $fh or die $!;
ok( !eval { align_sequences( $input, { mafft_path => $mock, tmp_dir => $dir } ); 1 }, 'Nonzero exit' );
my @work = glob "$dir/BIGSdb_alignment_*";
is( scalar @work, 0, 'Working directories removed' );
SKIP: {
	skip 'Set BIGSDB_TEST_MAFFT to an executable', 1 if !$ENV{'BIGSDB_TEST_MAFFT'};
	my $aligned = align_sequences( $input, { mafft_path => $ENV{'BIGSDB_TEST_MAFFT'}, tmp_dir => $dir } );
	is( scalar @$aligned, 2, 'Real MAFFT' );
}
subtest 'Protein stop restoration' => sub {
	my $records = [
		{
			id       => 'protein_1',
			sequence => 'MK*AX',
			weight   => 3
		}
	];
	my $aligned = align_protein_sequences($records);
	is( $aligned->[0]->{'sequence'}, 'MK*AX', 'Internal stop and original unknown residue preserved' );
	is( $aligned->[0]->{'weight'},   3,       'Protein weight preserved' );
};
subtest 'Restore stops across alignment gaps' => sub {
	my $records = [ { id => 'protein_1', sequence => 'MK*AX' }, { id => 'protein_2', sequence => 'MKAX' } ];
	{
		no warnings 'redefine';
		local *BIGSdb::SequenceAlignment::align_sequences = sub {
			($input) = @_;
			is( $input->[0]->{'sequence'}, 'MKXAX', 'Stop masked before alignment' );
			return [ { id => 'protein_1', sequence => 'MKXAX' }, { id => 'protein_2', sequence => 'MK-AX' } ];
		};
		my $aligned = align_protein_sequences($records);
		is( $aligned->[0]->{'sequence'}, 'MK*AX', 'Original stop restored' );
		is( $aligned->[1]->{'sequence'}, 'MK-AX', 'Alignment gap retained' );
	}
};
subtest 'Alignment helper is independent of execution framework' => sub {
	ok( !BIGSdb::SequenceAlignment->isa('BIGSdb::Plugin'),           'Alignment helper is not a plugin' );
	ok( !BIGSdb::SequenceAlignment->isa('BIGSdb::Offline::Service'), 'Alignment helper is not an offline service' );
	ok( !BIGSdb::SequenceAlignment->can('run_job'), 'Alignment helper has no job execution interface' );
	foreach my $function (
		qw(write_fasta read_fasta align_sequences
		validate_alignment align_protein_sequences)
	  )
	{
		can_ok( 'BIGSdb::SequenceAlignment', $function );
	}
};
done_testing;
