# frozen_string_literal: true

RSpec.describe OpenHAB::Core::Pages::Registry do
  after { OpenHAB::Core::Pages::Provider.instance.clear }

  it "enumerates and removes Ruby pages" do
    page = pages.build { layout_page "ruby_home" }

    expect(pages.to_a).to include(page)
    expect(pages).to be_key("ruby_home")
    expect(pages.remove(page)).to eq page
    expect(pages["ruby_home"]).to be_nil
    expect { pages.remove("ruby_home") }.to raise_error(ArgumentError, /not owned/)
  end

  it "updates owned pages by default and rejects duplicates when updates are disabled" do
    pages.build { layout_page "ruby_home", label: "Before" }
    pages.build { layout_page "ruby_home", label: "After" }

    expect(pages["ruby_home"].config["label"]).to eq "After"
    expect { pages.build(update: false) { layout_page "ruby_home" } }.to raise_error(ArgumentError, /already exists/)
  end

  it "rejects attempts to override the positional page UID" do
    expect do
      pages.build { page "ruby_home", uid: "other_page" }
    end.to raise_error(ArgumentError, /positional argument/)
    expect(pages["ruby_home"]).to be_nil
    expect(pages["other_page"]).to be_nil
  end

  it "rechecks ownership after evaluating the page block" do
    registry = pages
    foreign = org.openhab.core.ui.components.RootUIComponent.new("foreign_page", "oh-map-page")
    OpenHAB::Core::Pages::Provider.new(thread_provider: false) do |other|
      expect do
        registry.build { |builder| builder.layout_page("foreign_page") { other.add(foreign) } }
      end.to raise_error(ArgumentError, /another provider/)
      expect(registry["foreign_page"]).to eq foreign
      expect(OpenHAB::Core::Pages::Provider.instance.get("foreign_page")).to be_nil
    end
  end

  it "discards the local page when another provider wins during registration" do
    provider = OpenHAB::Core::Pages::Provider.instance
    registry = pages
    foreign = org.openhab.core.ui.components.RootUIComponent.new("foreign_page", "oh-map-page")
    OpenHAB::Core::Pages::Provider.new(thread_provider: false) do |other|
      allow(provider).to receive(:add).and_wrap_original do |add, page|
        other.add(foreign)
        add.call(page)
      end

      expect { registry.build { layout_page "foreign_page" } }.to raise_error(ArgumentError, /registry rejected/)
      expect(registry["foreign_page"]).to eq foreign
      expect(provider.get("foreign_page")).to be_nil
    end
  end

  it "leaves pages owned by other providers untouched" do
    provider_class = OpenHAB::Core::Pages::Provider
    provider_class.new(thread_provider: false) do |other|
      foreign = org.openhab.core.ui.components.RootUIComponent.new("foreign_page", "oh-map-page")
      other.add(foreign)

      expect(pages["foreign_page"]).to eq foreign
      expect { pages.build { layout_page "foreign_page" } }.to raise_error(ArgumentError, /another provider/)
      expect { pages.remove("foreign_page") }.to raise_error(ArgumentError, /not owned/)
      expect(pages["foreign_page"]).to eq foreign
    end

    expect(pages["foreign_page"]).to be_nil
  end

  it "protects pages created through MainUI's persistent provider" do
    persistent = OpenHAB::Core::Pages::Provider.registry.managed_provider
    persistent = persistent.get if persistent.is_a?(java.util.Optional)
    foreign = org.openhab.core.ui.components.RootUIComponent.new("mainui_page", "oh-layout-page")
    persistent.add(foreign)

    expect { pages.build { layout_page "mainui_page" } }.to raise_error(ArgumentError, /another provider/)
    expect { pages.remove("mainui_page") }.to raise_error(ArgumentError, /not owned/)
    expect(pages["mainui_page"]).to eq foreign
  ensure
    persistent&.remove("mainui_page")
  end
end
