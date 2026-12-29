# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuite, type: :model do
  it "is valid" do
    g_suite = create(:g_suite)
    expect(g_suite).to be_valid
  end

  describe "#domain" do
    context "when domain is missing" do
      it "is not valid" do
        g_suite = build(:g_suite)

        g_suite.domain = nil
        expect(g_suite).to_not be_valid

        g_suite.domain = " "
        expect(g_suite).to_not be_valid
      end
    end

    context "when domain is missing extension" do
      it "is not valid" do
        g_suite = build(:g_suite)

        g_suite.domain = "example"

        expect(g_suite).to_not be_valid
      end
    end
  end

  describe "#verification_key" do
    it "strips out the google verification key for only the value (bit of a misnomer at this point)" do
      g_suite = build(:g_suite)

      g_suite.verification_key = "google-site-verification=Cb-_ZL"

      g_suite.save!

      expect(g_suite.reload.verification_key).to eql("Cb-_ZL")
    end
  end

  describe "#verification_url" do
    it "generates it" do
      g_suite = build(:g_suite)

      result = g_suite.verification_url

      expect(result).to eql("https://www.google.com/webmasters/verification/verification?siteUrl=http://#{g_suite.domain}&priorities=vdns,vmeta,vfile,vanalytics")
    end
  end

  describe "#aasm_state" do
    let_it_be(:g_suite) { create(:g_suite) }

    it "defaults to configuring" do
      expect(g_suite).to be_creating
    end

    context "when attempting to mark configuring" do
      it "transitions" do
        expect do
          g_suite.mark_configuring!
        end.to change(g_suite, :configuring?).to(true)
      end

      context "when attempting to mark verifying" do
        before do
          g_suite.mark_configuring!
        end

        it "transitions" do
          expect do
            g_suite.mark_verifying!
          end.to change(g_suite, :verifying?).to(true)
        end

        context "when attempting to mark verified" do
          before do
            g_suite.mark_verifying!
          end

          it "transitions" do
            expect do
              g_suite.mark_verified!
            end.to change(g_suite, :verified?).to(true)
          end

          context "when attempting to go back to configuring" do
            it "fails transition" do
              expect do
                g_suite.mark_verifying!
              end.to raise_error(AASM::InvalidTransition)
            end
          end
        end
      end
    end
  end

  describe "activity feed" do
    around { |example| PublicActivity.with_tracking { example.run } }

    let(:g_suite) { create(:g_suite, domain: "example.org", aasm_state: "verifying") }

    def activities(key) = PublicActivity::Activity.where(trackable: g_suite, key: "g_suite.#{key}")

    it "logs one ownerless row for the organization when the domain is verified" do
      g_suite.mark_verified!

      expect(activities(:verified).sole).to have_attributes(owner: nil, event_id: g_suite.event_id, parameters: { domain: "example.org" })
    end

    it "logs a verification error that never passed" do
      g_suite.mark_verification_error!

      expect(activities(:verification_error).sole).to have_attributes(owner: nil, event_id: g_suite.event_id, parameters: { domain: "example.org", previously_verified: false })
    end

    it "logs a verified domain that stopped passing" do
      g_suite.mark_verified!
      g_suite.mark_verification_error!

      expect(activities(:verification_error).sole.parameters).to include(previously_verified: true)
    end

    it "logs nothing when a scan finds the domain already in error" do
      g_suite.mark_verification_error!

      expect { g_suite.mark_verification_error! }.to raise_error(AASM::InvalidTransition)
      expect(activities(:verification_error).count).to eq(1)
    end

    it "doesn't log the other steps" do
      g_suite = create(:g_suite)
      g_suite.mark_configuring!
      g_suite.mark_verifying!

      expect(PublicActivity::Activity.where(trackable: g_suite)).to be_empty
    end

    it "still verifies when logging fails" do
      allow(g_suite).to receive(:create_activity).and_raise("boom")

      expect { g_suite.mark_verified! }.not_to raise_error
      expect(g_suite.reload).to be_verified
    end
  end
end
