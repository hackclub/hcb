# frozen_string_literal: true

require "rails_helper"

RSpec.describe DisbursementPolicy, type: :policy do
  authz_equivalence do |event|
    private_org = create(:event)
    transparent = create(:event, is_public: true)
    unrestricted = create(:event, plan_type: Event::Plan::SalaryAccount)
    transfer = ->(source, destination) { Disbursement.new(source_event: source, destination_event: destination) }

    {
      "from the org to a private org"     => transfer.call(event, private_org),
      "from the org to a transparent org" => transfer.call(event, transparent),
      "from a private org to the org"     => transfer.call(private_org, event),
      "from an unrestricted org"          => transfer.call(unrestricted, private_org),
      "from the org to its parent"        => transfer.call(event, event.parent),
      "from no org to the org"            => transfer.call(nil, event),
      "from the org to no org"            => transfer.call(event, nil),
    }
  end
end
