#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use BIGSdb::SequenceAnalysis qw(get_sequence_stats get_site_stats get_consensus);
my $rows = [ { sequence => 'ACG-' }, { sequence => 'ATGN' }, { sequence => 'ATGA', weight => 2 } ];
my $s    = get_site_stats($rows);
is scalar @$s,              4,   'alignment length';
is $s->[0]{'entropy'},      0,   'invariant entropy';
is $s->[1]{'counts'}{'T'},  3,   'weighted count';
is $s->[1]{'conservation'}, .75, 'conservation';
ok abs( $s->[1]{'entropy'} - .811278124459 ) < 1e-10, 'entropy';
is $s->[1]{'diversity'},                        .5,     'diversity';
is $s->[3]{'coverage'},                         .5,     'coverage';
is $s->[3]{'gap_count'},                        1,      'gap';
is $s->[3]{'ambiguous_count'},                  1,      'ambiguity';
is get_consensus($rows),                        'ATGA', 'majority';
is get_consensus( $rows, { mode => 'iupac' } ), 'AYGA', 'IUPAC';
my $summary = get_sequence_stats($rows);
is $summary->{'record_count'},   3,    'records';
is $summary->{'sequence_count'}, 4,    'weighted count';
is $summary->{'mean_length'},    3.75, 'ungapped length';
is $summary->{'valid_count'},    14,   'valid residues';
ok abs( $summary->{'gc_proportion'} - 5 / 14 ) < 1e-10, 'GC';
my $p = get_site_stats( [ { sequence => 'A*X-' }, { sequence => 'CAX-' } ], { data_type => 'peptide' } );
is $p->[1]{'stop_count'},                                                   1,      'stop';
is $p->[2]{'entropy'},                                                      undef,  'no valid residues';
is $p->[1]{'diversity'},                                                    undef,  'one valid residue';
is get_consensus( [ { sequence => 'A*X-' } ], { data_type => 'peptide' } ), 'AXX-', 'peptide consensus';
is_deeply get_site_stats( [] ), [], 'empty';
is get_consensus( [] ),                       '',    'empty consensus';
is get_sequence_stats( [] )->{'mean_length'}, undef, 'empty mean';
is_deeply get_site_stats( [ { sequence => '' } ] ), [], 'zero length';
my $multi = get_site_stats( [ map { { sequence => $_ } } qw(A C G T) ] );
is $multi->[0]{'entropy'},                                  2,   'four residues';
is $multi->[0]{'diversity'},                                1,   'all different';
is get_consensus( [ map { { sequence => $_ } } qw(T A) ] ), 'A', 'deterministic tie';

foreach my $bad (
	[ { sequence => 'A' }, { sequence => 'AA' } ],
	[ { sequence => 'A', weight => 0 } ],
	[ { sequence => 'A', weight => 1.5 } ],
	[ { sequence => 'A C' } ]
  )
{
	eval { get_site_stats($bad) };
	ok $@, 'invalid input rejected';
}
done_testing;
