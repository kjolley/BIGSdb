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
package BIGSdb::Offline::Service;
use strict;
use warnings;
use 5.010;
use BIGSdb::Exceptions;

sub new {
	my ( $class, $args ) = @_;
	my $self = {%$args};
	bless $self, $class;
	return $self;
}

sub get_attributes {
	return {};
}

sub run_job {    ## no critic (Subroutines::RequireFinalReturn)
	BIGSdb::Exception::Plugin->throw('Computational service does not implement run_job.');
}
1;
