# frozen_string_literal: true

module UserService
  class SyncWithLoops
    def initialize(user_id:, queue: Limiter::RateQueue.new(2, interval: 1), new_user: false)
      @user = User.includes(:events).find(user_id)
      @queue = queue
      @new_user = new_user
    end

    def run
      return if @user.onboarding?

      if @user.teenager
        # The additional `find` is a safety against Airtable query injection
        user = EmailsTable.all(filter: "{Email} = \"#{@user.email}\"").find { |record| record["Email"] == @user.email }
        user ||= EmailsTable.new("Email" => @user.email)

        user["Full Name"] = "Preferred name: \"#{@user.preferred_name}\", Legal name: \"#{@user.full_name}\""
        user["Date of Birth"] = @user.birthday
        user["Address"] = @user.stripe_cardholder&.full_address if !@user.stripe_cardholder&.default_billing_address?
        user["HCB Signed Up At"] = @user.created_at
        user["HCB Last Seen At"] = @user.last_seen_at
        user["HCB Last Login At"] = @user.last_login_at
        user["HCB Has Active Org?"] = @user.events.active.any?
        user["HCB Has Card Grant?"] = @user.card_grants.any?

        user.save

        @user.update(subscribed_to_loops_at: Time.now) if @user.subscribed_to_loops_at.nil?
      else
        body = {
          email: @user.email,
          firstName: @user.first_name,
          lastName: @user.last_name,
          hcbSignedUpAt: format_unix(@user.created_at),
          birthday: format_unix(@user.birthday),
          hcbLastSeenAt: format_unix(@user.last_seen_at),
          hcbLastLoginAt: format_unix(@user.last_login_at),
          hcbHasActiveOrg: @user.events.active.any?,
          hcbHasCardGrant: @user.card_grants.any?
        }.compact_blank

        if @user.subscribed_to_loops_at.nil?
          body[:mailingLists] = {
            # https://loops.so/docs/contacts/mailing-lists#api
            Credentials.fetch(:LOOPS, :MAILING_LIST) => true
          }
          @user.update(subscribed_to_loops_at: Time.now)
        end
        body[:userGroup] = "HCB Adult"
        body[:subscribed] = true if contact_details.nil?
        body[:source] = "HCB" if contact_details.nil?

        body.merge!(billing_address)

        update(body:)
      end
    end

    private

    def billing_address
      cardholder = @user.stripe_cardholder
      return {} if !cardholder || cardholder.default_billing_address? || (loops_has_address? && contact_details["addressLastUpdatedAt"].present? && format_unix(cardholder.updated_at) < format_unix(Time.parse(contact_details["addressLastUpdatedAt"])))

      {
        addressLine1: cardholder.address_line1,
        addressLine2: cardholder.address_line2,
        addressCity: cardholder.address_city,
        addressState: cardholder.address_state,
        addressZipCode: cardholder.address_postal_code,
        addressCountry: cardholder.address_country,
        addressLastUpdatedAt: format_unix(cardholder.updated_at)
      }.compact_blank
    end

    def contact_details
      return @contact_details if defined?(@contact_details)

      @contact_details = begin
        @queue.shift
        conn = Faraday.new(url: "https://app.loops.so/")

        resp = conn.send(:get) do |req|
          req.url("api/v1/contacts/find")
          req.headers["Authorization"] = "Bearer #{Credentials.fetch(:LOOPS)}"
          req.params[:email] = @user.email
        end

        resp.body.strip == "[]" ? nil : JSON[resp.body][0]
      rescue => e
        Rails.error.unexpected "Received exception #{e.full_message} while attempting to get contact details for email #{@user.email} from Loops."
        raise e
      end
    end

    def update(body:)
      @queue.shift
      conn = Faraday.new(url: "https://app.loops.so/")

      conn.send(:post) do |req|
        req.url("api/v1/contacts/update")
        req.body = body.to_json
        req.headers["Content-Type"] = "application/json"
        req.headers["Authorization"] = "Bearer #{Credentials.fetch(:LOOPS)}"
      end

    end

    def format_unix(timestamp)
      timestamp&.to_datetime&.strftime("%Q")&.to_i # as milliseconds
    end

    def loops_has_address?
      # To consider a contact as having an address, it must have a line 1, city, and country present.
      # Some international addresses don't have the concept for states or zip codes.
      contact_details&.[]("addressLine1").present? &&
        contact_details["addressCity"].present? &&
        contact_details["addressCountry"].present?
    end

  end
end
