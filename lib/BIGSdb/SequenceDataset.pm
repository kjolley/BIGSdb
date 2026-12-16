#Written by Keith Jolley
#Copyright (c) 2026, University of Oxford
#E-mail: keith.jolley@biology.ox.ac.uk
#
#This file is part of Bacterial Isolate Genome Sequence Database (BIGSdb).
#
#BIGSdb is free software: you can redistribute it and/or modify
#it under the terms of the GNU General Public License as published by
#the Free Software Foundation, either version 3 of the License, or
#(at your option) any later version.
#
#BIGSdb is distributed in the hope that it will be useful,
#but WITHOUT ANY WARRANTY; without even the implied warranty of
#MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#GNU General Public License for more details.
#
#You should have received a copy of the GNU General Public License
#along with BIGSdb.  If not, see <http://www.gnu.org/licenses/>.
package BIGSdb::SequenceDataset;
use strict;
use warnings;
use 5.010;
use Exporter qw(import);
our @EXPORT_OK = qw(group_sequence_records get_dataset_counts get_dataset_isolate_ids get_sequence_allele_index);

sub group_sequence_records {
	my ($records) = @_;
	my %sequence_index;
	my @groups;
	my %membership;
	foreach my $record (@$records) {
		my $sequence = uc $record->{'sequence'};
		next if !length $sequence;
		my $index = $sequence_index{$sequence};
		if ( !defined $index ) {
			$index = scalar @groups;
			$sequence_index{$sequence} = $index;
			my $group_id = 'sequence_' . ( $index + 1 );
			push @groups,
			  {
				id       => $group_id,
				sequence => $sequence,
				weight   => 0
			  };
		}
		my $group = $groups[$index];
		$group->{'weight'}++;
		my $member = { id => "$record->{'id'}" };
		foreach my $field (qw(isolate_id allele_id)) {
			$member->{$field} = $record->{$field}
			  if defined $record->{$field};
		}
		push @{ $membership{ $group->{'id'} } }, $member;
	}
	return {
		records    => \@groups,
		membership => \%membership
	};
}

sub get_dataset_counts {
	my ($dataset) = @_;
	my $occurrences = 0;
	my %isolates;
	foreach my $record ( @{ $dataset->{'records'} } ) {
		$occurrences += $record->{'weight'} // 1;
	}
	foreach my $members ( values %{ $dataset->{'membership'} // {} } ) {
		foreach my $member (@$members) {
			$isolates{ $member->{'isolate_id'} } = 1
			  if defined $member->{'isolate_id'};
		}
	}
	return {
		distinct_sequences   => scalar @{ $dataset->{'records'} },
		sequence_occurrences => $occurrences,
		isolate_count        => scalar keys %isolates
	};
}

sub get_dataset_isolate_ids {
	my ($membership) = @_;
	my %ids;
	foreach my $members ( values %$membership ) {
		foreach my $member (@$members) {
			$ids{ $member->{'isolate_id'} } = 1
			  if defined $member->{'isolate_id'};
		}
	}
	return [ sort { $a <=> $b } keys %ids ];
}

sub get_sequence_allele_index {
	my ($membership) = @_;
	return if ref $membership ne 'HASH';
	my %index;
	foreach my $id ( keys %$membership ) {
		my $members = $membership->{$id};
		return if ref $members ne 'ARRAY' || !@$members;
		my %alleles;
		foreach my $member (@$members) {
			return if ref $member ne 'HASH';
			my $allele_id = $member->{'allele_id'};
			return if !defined $allele_id || ref $allele_id || !length $allele_id;
			$alleles{$allele_id} = 1;
		}
		$index{$id} = [ sort keys %alleles ];
	}
	return \%index;
}
1;
