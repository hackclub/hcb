# frozen_string_literal: true

# Keep factory events off the ids the app reserves for its own organizations.
#
# Code like FeeRevenue#event and StripeServiceFee#event looks up Hack Club Bank
# and other house organizations by the fixed ids in
# EventMappingEngine::EventIds, so specs create them with those ids
# (`create(:event, id: EventMappingEngine::EventIds::HACK_CLUB_BANK)`). An
# explicit id doesn't advance events_id_seq, so once earlier specs in the
# process had created enough events for the sequence to reach that id, the
# next factory event in the same example collided with it ("duplicate key value
# violates unique constraint events_pkey"), only for some seeds and shard
# splits.
#
# Starting the sequence past every reserved id means a factory event never gets
# one of them.
RSpec.configure do |config|
  config.before(:suite) do
    ActiveRecord::Base.connection.execute(<<~SQL.squish)
      ALTER SEQUENCE events_id_seq RESTART WITH 1000000
    SQL
  end
end
