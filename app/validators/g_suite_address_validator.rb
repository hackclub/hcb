# frozen_string_literal: true

# An address on the record's own Google Workspace domain, with a username that
# follows Google's rules: https://support.google.com/a/answer/9193374
#
#   validates :address, g_suite_address: { max_username_length: 64 }, on: :create
class GSuiteAddressValidator < ActiveModel::EachValidator
  # Spells out both cases because /i also matches some non-ASCII letters, like
  # the Kelvin sign (U+212A).
  USERNAME_FORMAT = /\A(?!\.)(?!.*\.\.)[A-Za-z0-9._'-]+(?<!\.)\z/

  def validate_each(record, attribute, value)
    return if value.blank? # for the presence validation to report

    username, _at, domain = value.rpartition("@")

    if domain != record.g_suite.domain
      record.errors.add(attribute, "must be on the #{record.g_suite.domain} domain")
    elsif !username.match?(USERNAME_FORMAT)
      record.errors.add(attribute, "can only have letters, numbers, dashes, underscores, apostrophes, and periods before the @, and can't start or end with a period or have two in a row")
    elsif username.length > options[:max_username_length]
      record.errors.add(attribute, "can't be longer than #{options[:max_username_length]} characters before the @")
    end
  end

end
