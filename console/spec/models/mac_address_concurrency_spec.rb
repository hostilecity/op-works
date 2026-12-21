require "rails_helper"

# Two allocations at once never give out one address (VOLUME-REBUILD; review of #359): the table lock keeps them apart.
# Runs outside the test transaction, so each thread commits on its own connection.
RSpec.describe MacAddress do
  self.use_transactional_tests = false

  after { described_class.where(tenant: "race").delete_all }

  it "gives four allocations at once four different addresses" do
    gate = Concurrent::CountDownLatch.new(1)
    threads = Array.new(4) do |i|
      Thread.new do
        gate.wait
        ActiveRecord::Base.connection_pool.with_connection { described_class.allocate!(tenant: "race", name: "vm-#{i}") }
      rescue StandardError => e
        e
      end
    end
    gate.count_down

    expect(threads.map(&:value)).to match_array((1..4).map { described_class.address_for(_1) })
    expect(described_class.where(tenant: "race").count).to eq(4)
  end
end
