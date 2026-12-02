#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use CGI;
use BIGSdb::Plugins::LocusExplorer;

{
	package MockSelectionLocusExplorer;
	use parent qw(BIGSdb::Plugins::LocusExplorer);

	sub get_allele_id_list {
		my ($self) = @_;
		return $self->{'query_ids'};
	}
}

my $available = [qw(1 2 3 abc-1)];

sub make_plugin {
	my ($params) = @_;
	return bless {
		cgi       => CGI->new($params),
		query_ids => [qw(1 3)]
	  },
	  'MockSelectionLocusExplorer';
}

subtest 'Default selection' => sub {
	my $plugin = make_plugin( {} );
	my $result = $plugin->_resolve_allele_selection( 'test', $available );

	is( $result->{'mode'}, 'all', 'All alleles selected by default' );
	is_deeply( $result->{'allele_ids'}, $available, 'Complete catalogue selected' );
};

subtest 'Custom selection' => sub {
	my $plugin = make_plugin(
		{
			selection         => 'custom',
			allele_paste_list => "1\n3\nabc-1\n1"
		}
	);

	my $result = $plugin->_resolve_allele_selection( 'test', $available );

	is_deeply( $result->{'allele_ids'}, [qw(1 3 abc-1)], 'Custom identifiers validated and deduplicated' );
	ok( !$result->{'error'}, 'No validation error' );
};

subtest 'Invalid identifiers' => sub {
	my $plugin = make_plugin(
		{
			selection         => 'custom',
			allele_paste_list => "1\n999"
		}
	);

	my $result = $plugin->_resolve_allele_selection( 'test', $available );

	ok( $result->{'error'}, 'Invalid identifier rejected' );
	is_deeply( $result->{'allele_ids'}, [], 'No partial analysis' );
};

subtest 'Reserved identifiers' => sub {
	my $plugin = make_plugin(
		{
			selection         => 'custom',
			allele_paste_list => "0\nN\nP"
		}
	);

	my $result = $plugin->_resolve_allele_selection( 'test', $available );

	ok( $result->{'error'}, 'Reserved identifiers rejected' );
};

subtest 'Empty custom selection' => sub {
	my $plugin = make_plugin(
		{
			selection         => 'custom',
			allele_paste_list => q()
		}
	);

	my $result = $plugin->_resolve_allele_selection( 'test', $available );

	is_deeply( $result->{'allele_ids'}, [], 'Empty selection remains empty' );
};

subtest 'Query selection' => sub {
	my $plugin = make_plugin(
		{
			query_file => 'BIGSdb123.txt'
		}
	);

	my $result = $plugin->_resolve_allele_selection( 'test', $available );

	is( $result->{'mode'}, 'query', 'Query mode selected by default' );
	is_deeply( $result->{'allele_ids'}, [qw(1 3)], 'Query identifiers retained' );
};

subtest 'Failed query selection' => sub {
	my $plugin = make_plugin(
		{
			query_file => 'BIGSdb123.txt'
		}
	);
	$plugin->{'query_ids'} = undef;

	my $result = $plugin->_resolve_allele_selection( 'test', $available );

	ok( $result->{'error'}, 'Failed query reported' );
	is_deeply( $result->{'allele_ids'}, [], 'No fallback to all alleles' );
};

subtest 'Locus change' => sub {
	my $plugin = make_plugin(
		{
			selection         => 'custom',
			selection_locus   => 'previous_locus',
			allele_paste_list => '999'
		}
	);

	my $result = $plugin->_resolve_allele_selection( 'test', $available );

	is( $result->{'mode'}, 'all', 'Selection reset after locus change' );
	is_deeply( $result->{'allele_ids'}, $available, 'New catalogue selected' );
};

subtest 'Legacy selection' => sub {
	my $plugin = make_plugin(
		{
			allele_ids => [qw(1 3)]
		}
	);

	my $result = $plugin->_resolve_allele_selection( 'test', $available );

	is( $result->{'mode'}, 'custom', 'Legacy selection recognised' );
	is_deeply( $result->{'allele_ids'}, [qw(1 3)], 'Legacy identifiers retained' );
};

done_testing;
