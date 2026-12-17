# frozen_string_literal: true

RSpec.describe "mock_thing_actions", order: :defined do
  before do
    install_addon "binding-astro", ready_markers: "openhab.xmlThingTypes"

    things.build do
      thing "astro:sun:home", "Astro Sun Data", config: { "geolocation" => "0,0" }
    end
  end

  let(:thing) { things["astro:sun:home"] }
  let(:actions) { double }

  it "has no actions by default, as in openHAB" do
    expect(thing.actions).to be_nil
    expect { thing.elevation }.to raise_error(NoMethodError)
  end

  it "provides the actions to the thing's binding scope" do
    allow(actions).to receive(:elevation).and_return(300)

    expect(mock_thing_actions(thing, actions)).to be actions

    expect(thing.actions("astro").elevation).to be 300
    expect(thing.elevation).to be 300
  end

  it "allows expectations on the actions" do
    expect(mock_thing_actions(thing, actions)).to receive(:elevation).and_return(5)

    expect(thing.elevation).to be 5
  end

  it "only provides the actions to the scope given" do
    mock_thing_actions(thing, actions, scope: "custom.scope")

    expect(thing.actions("custom.scope")).not_to be_nil
    expect(thing.actions("astro")).to be_nil
  end

  it "replaces the actions registered earlier for the same thing and scope" do
    mock_thing_actions(thing, double(elevation: 1))
    mock_thing_actions(thing, double(elevation: 2))

    expect(thing.elevation).to be 2
  end

  it "does not answer methods the actions lack" do
    mock_thing_actions(thing, actions)

    expect { thing.elevation }.to raise_error(NoMethodError)
  end

  it "accepts a scope that is a symbol" do
    mock_thing_actions(thing, actions, scope: :"custom.scope")

    expect(thing.actions("custom.scope")).not_to be_nil
  end

  it "does not let the registered object's own methods shadow its actions" do
    mock_thing_actions(thing, double(actions: 1, thing_handler: 2))

    expect(thing.actions("astro").actions).to be 1
    expect(thing.actions("astro").thing_handler).to be 2
  end

  it "stops providing the actions after a reset, even if one is already unregistered" do
    mock_thing_actions(thing, actions)
    OpenHAB::RSpec::Mocks::ThingActions.reset
    OpenHAB::RSpec::Mocks::ThingActions.reset

    expect(thing.actions).to be_nil
  end

  it "requires the thing to have a handler" do
    things.build { thing "astro:sun:nohandler", "No handler", config: { "geolocation" => "0,0" } }
    handlerless = things["astro:sun:nohandler"]
    allow(handlerless).to receive(:handler).and_return(nil)

    expect { mock_thing_actions(handlerless, actions) }.to raise_error(ArgumentError, /no handler/)
  end

  # The group runs in the order defined, so this one comes after the examples above that registered actions.
  context "when run after examples that registered actions" do
    it "has no actions again" do
      expect(thing.actions).to be_nil
    end
  end
end
