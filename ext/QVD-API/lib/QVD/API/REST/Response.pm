package QVD::API::REST::Response;
use strict;
use warnings;
use Moo;
use Clone qw(clone);
use Scalar::Util qw(blessed);

# This class is intended to build a successful response of the API.
# The object which this class implements takes the output of a method 
# in QVD::API (a list of DBIx::Class objects) and builds a corresponding JSON

# So the main processing in this class is to map from DBIx::Class objects to
# HASH structures suitable to be encoded as JSON.

# 'data' is the parameter in which the output of the QVD::API method
# is provided to the constructor
has 'data', is => 'ro', isa => sub { die "Invalid type" unless ref(+shift) eq 'HASH'; }, default => sub {{};};

# This is the model used to know what fields to retrieve are available 
# for the action executed
has 'qvd_object_model', is => 'ro', isa => sub { die "Invalid type" unless ref(+shift) eq 'QVD::API::REST::Model'; };

# This is the original request that the API received
has 'json_wrapper', is => 'ro', isa => sub { die "Invalid type" unless ref(+shift) eq 'QVD::API::REST::JSON'; };

sub BUILD
{
    my $self = shift;

    if (defined($self->qvd_object_model)) {
        my $rows = $self->data->{rows};
        if (defined( $rows )) {
            $self->data->{rows} = $self->_process_data_array( $rows );
        } else {
            $self->{data} = ($self->_process_data_array( [ $self->data ] ))->[0];
        }
    
        eval { delete $self->data->{extra} };
    
        $self->data->{status} = 0;
        $self->data->{message} = 'Successful completion';
    }
}

sub _process_data_array
{
    my $self = shift;
    my $elements = shift;

    my $processed_elements = [ map { $self->_process_element($_) } @{$elements} ];

    return $processed_elements;
}

sub _process_element
{
    my ($self, $element) = @_;

    my $result = {};
    $self->{has_property_cache} //= {};

    for my $field (@{$self->_get_field_list})
    {
        if ($self->{has_property_cache}->{$field} || $self->qvd_object_model->has_property($field))
        {
            $result->{$field} = $self->_get_property_value($element, $field);
            $self->{has_property_cache}->{$field} = 1;
        }
        else
        {
            $result->{$field} = eval { 
                blessed($element) ?
                    $self->_get_dbix_object_value($element, $field) : 
                    $element->{$field}
            };
            print $@ if $@;
        }
    }

    return $result;
}

sub _get_dbix_object_value
{
    my ($self, $dbix_object, $field) = @_;

    my $dbix_field_key = $self->qvd_object_model->map_field_to_dbix_format($field);
    my ($table,$column) = $dbix_field_key =~ /^(.+)\.(.+)$/;

    if($table eq 'me') {
        return $dbix_object->$column;
    } elsif ($table eq 'view') {
        # view is a special prefix that says that
        # the value of this field must be provided by a related view
        # whose result was saved in the 'extra'
        return ($self->data->{extra}->{$dbix_object->id}->$column);
    } else {
        my $table_obj = $dbix_object->$table;
        if (!$table_obj) {
            warn("Failed to get table object for table $table from $dbix_object. Wanted to get value of $column");
            return;
        }
        return $table_obj->$column;
    }
    return ($dbix_object->$table,$column);
}

sub _get_property_value
{
    my ($self,$dbix_object,$property) = @_;

    # Issue #5963: $dbix_object puede ser un hashref plano (HashRefInflator)
    # en vez de un DBIx::Class Row - ->id no existe en ese caso, usar ->{id}.
    my $obj_id = blessed($dbix_object) ? $dbix_object->id : $dbix_object->{id};
    my $properties = $self->data->{extra}->{$obj_id}->properties;
    for my $prop_id (keys %$properties) {
        if ($properties->{$prop_id}->{key} eq $property)
        {
            return $properties->{$prop_id}->{value};
        }
    }

    return undef;
};

sub _get_field_list
{
    my ($self) = @_;

    my @available_fields;

    if ($self->json_wrapper->fields_list)
    {
        @available_fields = $self->json_wrapper->fields_list;
    }
    else
    {
        if ( $self->{field_cache} ) {
            @available_fields = @{ $self->{field_cache} };
        } else {

            @available_fields = $self->qvd_object_model->available_fields;
        
            my $admin = $self->qvd_object_model->current_qvd_administrator;
            # This grep deletes from the output fields the admin doesn't have acls for
            @available_fields = grep  { $admin->re_is_allowed_to($self->qvd_object_model->get_acls_for_field($_)) }
                @available_fields;

            $self->{field_cache} = \@available_fields;
        }
    }

    return \@available_fields;
}

#############################################################################

# Returns a HASH structure suitable to be encoded as JSON.

sub json
{
    my $self = shift;
    return clone ($self->data);
}

1;
