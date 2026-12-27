# frozen_string_literal: true

require "rails_helper"

RSpec.describe LegalEntitiesHelper do
  describe "#masked_tin_tag" do
    it "hides the TIN even from the taxpayer, without contacting TaxBandits" do
      form = build(:tax_form, :completed)
      expect(TaxbanditsService).not_to receive(:get_list_entry)

      expect(helper.masked_tin_tag(form, viewable: true)).to include("hidden")
    end
  end
end
