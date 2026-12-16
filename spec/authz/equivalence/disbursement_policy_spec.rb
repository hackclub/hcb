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

  # The harness asks rules without arguments, so can_send? and can_receive?
  # are only compared at their default role. The facade forwards `role:` by
  # hand; a facade that dropped it would still pass everything above.
  AuthorizationMatrix::PERSONAS.each do |persona|
    it "answers can_send? and can_receive? at every role like Pundit for #{persona.to_s.tr("_", " ")}" do
      event = authz_org
      other = create(:event, is_public: false)
      user = authz_user(persona, event)
      records = {
        "from the org"    => Disbursement.new(source_event: event, destination_event: other),
        "to the org"      => Disbursement.new(source_event: other, destination_event: event),
        "between no orgs" => Disbursement.new,
      }

      differences = AuthzEquivalence::SURFACES.keys.flat_map do |surface|
        context = authz_equivalence_context(user, surface)
        records.to_a.product(%i[can_send? can_receive?], %i[reader member manager]).filter_map do |(label, record), rule, role|
          pundit = AuthzEquivalence.outcome { PunditLegacy::DisbursementPolicy.new(context, record).public_send(rule, role:) }
          authz = AuthzEquivalence.outcome { described_class.new(context, record).public_send(rule, role:) }
          "#{surface}, #{label}: #{rule}(role: #{role.inspect}) was #{pundit} with Pundit, #{authz} with Authz" unless pundit == authz && !AuthzEquivalence.raised?(pundit)
        end
      end

      expect(differences).to be_empty, differences.join("\n")
    end
  end

  it "tells the roles apart in can_send? and can_receive?" do
    event = authz_org
    reader = authz_user(:reader, event)
    sending = Disbursement.new(source_event: event, destination_event: create(:event, is_public: false))
    receiving = Disbursement.new(source_event: create(:event, is_public: false), destination_event: event)

    expect(described_class.new(reader, sending).can_send?(role: :reader)).to be(true)
    expect(described_class.new(reader, sending).can_send?(role: :member)).to be(false)
    expect(described_class.new(reader, sending).can_send?).to be(false)
    expect(described_class.new(reader, receiving).can_receive?(role: :reader)).to be(true)
    expect(described_class.new(reader, receiving).can_receive?(role: :member)).to be(false)
    expect(described_class.new(reader, receiving).can_receive?).to be(false)
  end
end
