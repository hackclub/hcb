# frozen_string_literal: true

module StripeCardholderService
  class Create
    def initialize(current_user:, ip_address:, event_id:)
      @current_user = current_user
      @ip_address = ip_address
      @event_id = event_id
    end

    def run
      raise ArgumentError, "not permitted under spend only plan" if event.unapproved?
      raise ArgumentError, "phone number must be verified before creating a cardholder" unless @current_user.phone_number_verified_or_bypassed?

      ActiveRecord::Base.transaction do
        stripe_cardholder = ::StripeCardholder.create!(attrs)

        remote_cardholder = ::StripeService::Issuing::Cardholder.create(remote_attrs)

        stripe_cardholder.update!(stripe_id: remote_cardholder.id)

        stripe_cardholder
      end
    end

    private

    def attrs
      {
        user: @current_user,
        stripe_name: name,
        stripe_email: email,
        stripe_phone_number: phone_number,
      }
    end

    def remote_attrs
      {
        name:,
        email:,
        phone_number:,
        type: cardholder_type,
        billing: {
          address: StripeCardholder::DEFAULT_BILLING_ADDRESS.compact
        },
        individual: {
          first_name: StripeCardholder.first_name(@current_user),
          last_name: StripeCardholder.last_name(@current_user),
          dob: DateOfBirthAgeRestrictedExtractor.new(user: @current_user).run,
          card_issuing: {
            user_terms_acceptance: {
              date: DateTime.now.to_i,
              ip: @ip_address
            }
          }
        }
      }
    end

    def email
      @current_user.email
    end

    def phone_number
      @current_user.phone_number_for_stripe
    end

    # Stripe never lets this be changed, so refuse a name it can't print rather
    # than fixing it up into something the user hasn't seen.
    def name
      @name ||= begin
        name = @current_user.name_on_cards
        field = if @current_user.card_name.present?
                  "card name"
                elsif @current_user.preferred_name.present?
                  "preferred name"
                else
                  "legal name"
                end
        StripeCardholder.ensure_latin_name!(name, field:)

        problem = User::CardName.problem(name)
        if problem
          raise Errors::StripeInvalidNameError, "Your #{field} can't be used on cards. #{User::CardName::PROBLEMS.fetch(problem)} Please update it in your settings."
        end

        name
      end
    end

    def cardholder_type
      "individual"
    end

    def event
      @event ||= Event.find(@event_id)
    end

  end
end
