# frozen_string_literal: true

module OpenHAB
  #
  # Contains loaded Ruby transformations as class methods
  #
  # Only during testing.
  #
  # @example Corresponds to `transform/compass.script`
  #   OpenHAB::Transform.compass("59 °")
  #
  # @example Corresponds to `transform/compass.script`
  #   OpenHAB::Transform.compass("30", param: "7")
  #
  module Transform
    class << self
      # @!visibility private
      def add_script(modules, script)
        full_name = modules.join("/")
        name = modules.pop
        engine = engine_factory.script_engine
        (@scripts ||= {})[full_name] = [engine, script]
        Core::ScriptHandlingCallbacks.script_unloaded_hooks[0] << proc { engine.close }

        mod = modules.inject(self) { |m, n| m.const_get(n, false) }
        mod.singleton_class.define_method(name) do |input, **kwargs|
          Transform.send(:transform, full_name, input, kwargs)
        end
      end

      private

      def engine_factory
        @engine_factory ||= org.jruby.embed.jsr223.JRubyEngineFactory.new
      end

      def transform(name, input, kwargs)
        engine, source, script = @scripts.fetch(name)
        ctx = engine.context
        ctx.set_attribute("input", input.to_s, javax.script.ScriptContext::ENGINE_SCOPE)
        kwargs.each do |(k, v)|
          ctx.set_attribute(k.to_s, v.to_s, javax.script.ScriptContext::ENGINE_SCOPE)
        end
        # Parse after input and parameters have been injected as local variables.
        script ||= @scripts[name][2] = engine.compile(source)
        script.eval
      end
    end
  end

  module RSpec
    #
    # Provides helper methods for use in specs, to easily work with and adjust
    # the openHAB environment.
    #
    # These methods are automatically available in RSpec spec blocks, as well
    # as other per-spec hooks like `before` and `after`. You can also call them
    # explicitly.
    #
    module Helpers
      module BindingHelper
        # @!visibility private
        def add_kwargs_to_current_binding(binding, kwargs)
          kwargs.each { |(k, v)| binding.local_variable_set(k, v) }
        end
      end
      private_constant :BindingHelper

      # Yard crashes on this; be tricky so it doesn't realize what's going on
      s = singleton_class
      s.include(Helpers)

      module_function

      #
      # Reconfigure all items to autoupdate
      #
      # To bypass any items configured to not autoupdate, waiting for the binding to update them.
      #
      # @return [void]
      #
      # @deprecated
      def autoupdate_all_items
        # no-op
      end

      #
      # Force things to come online that are missing their thing type
      #
      # As of openHAB 4.0, things that are missing their thing type will not
      # come online immediately. This especially impacts bindings that
      # dynamically generate their thing types, but don't persist those
      # thing types. You can use this method to force them to come online
      # immediately.
      #
      # @return [void]
      #
      def initialize_missing_thing_types
        thing_manager = OpenHAB::OSGi.service("org.openhab.core.thing.ThingManager")
        thing_manager.class.field_reader :missingPrerequisites
        first = true
        thing_manager.missingPrerequisites.each_value do |prereq|
          if first
            prereq.class.field_accessor :timesChecked
            first = false
          end
          prereq.timesChecked = 60
        end
        m = thing_manager.class.java_class.get_declared_method(:checkMissingPrerequisites)
        m.accessible = true
        suspend_rules do
          m.invoke(thing_manager)
        end
      end

      #
      # Execute all due time-based rule triggers and pending timers.
      # Recurring rule triggers fire once per call, skipping missed occurrences.
      #
      # @return [void]
      #
      def execute_timers
        raise "Cannot execute timers when timers aren't mocked" unless self.class.mock_timers?

        now = ZonedDateTime.now
        Mocks::CronScheduler.execute_timers(now)
        DSL::TimerManager.instance.instance_variable_get(:@timers).each_key do |t|
          t.execute if t.active? && t.execution_time <= now
        end
      end

      #
      # Wait `duration` seconds, then execute any pending timers
      #
      # If timers are mocked, it will use Timecop. If they're not mocked, it
      # will just sleep for `duration`
      #
      # @return [void]
      #
      def time_travel_and_execute_timers(duration)
        if self.class.mock_timers?
          Timecop.frozen? ? Timecop.freeze(duration) : Timecop.travel(duration)
          execute_timers
        else
          sleep duration
        end
      end

      #
      # Suspend rules for the duration of the block
      #
      # @return [Object] The return value from the block.
      #
      def suspend_rules(&)
        SuspendRules.suspend_rules(&)
      end

      #
      # Calls the block repeatedly until the expectations inside pass.
      #
      # @param [Duration] how_long how long to keep trying before giving up
      # @yield
      # @return [void]
      def wait(how_long = 2.seconds)
        start = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        begin
          yield
        rescue ::RSpec::Expectations::ExpectationNotMetError,
               ::RSpec::Mocks::MockExpectationError
          raise if Process.clock_gettime(Process::CLOCK_MONOTONIC) > start + how_long.to_f

          sleep 0.1
          retry
        end
      end

      #
      # Manually send an event to a trigger channel
      #
      # @param [String, Core::Things::Channel, Core::Things::ChannelUID] channel The channel to trigger.
      # @param [String] event The event data to send to the channel.
      # @return [void]
      #
      def trigger_channel(channel, event = "")
        channel = org.openhab.core.thing.ChannelUID.new(channel) if channel.is_a?(String)
        channel = channel.uid if channel.is_a?(org.openhab.core.thing.Channel)
        thing = channel.thing
        thing.handler.callback.channel_triggered(nil, channel, event)
      end

      #
      # Send an openHAB event through the event bus, triggering matching rules.
      # The event supplies its own type, topic, payload, and source.
      #
      # @param [org.openhab.core.events.Event] event The event to send.
      # @return [void]
      #
      # @example
      #   trigger_event(OpenHAB::Core::Events::ItemEventFactory.create_command_event("Light", ON))
      #
      def trigger_event(event)
        Core::Events.publisher.post(event)
      end

      #
      # Require all files configured to be autorequired with the jrubyscripting addon in openHAB.
      #
      # This method is normally called by RSpec hooks.
      #
      # @return [void]
      #
      def autorequires
        ENV["RUBYLIB"] ||= ""
        ENV["RUBYLIB"] += ":" unless ENV["RUBYLIB"].empty?
        ENV["RUBYLIB"] += rubylib_dirs.join(":")

        $LOAD_PATH.unshift(*ENV["RUBYLIB"]
          .split(File::PATH_SEPARATOR)
            .reject(&:empty?)
            .reject do |path|
                             $LOAD_PATH.include?(path)
                           end)

        requires = jrubyscripting_config&.get("require") || ""
        requires.split(",").each do |f|
          require f.strip
        end
      end

      #
      # Launch the karaf instance
      #
      # This method is normally called by RSpec hooks.
      #
      # @return [void]
      # @see Configuration
      #
      def launch_karaf(include_bindings: true,
                       include_jsondb: true,
                       private_confdir: false,
                       use_root_instance: false)
        return attach_runtime if defined?(OpenHAB::Thermos.context) && OpenHAB::Thermos.context

        karaf = Karaf.new("#{Dir.pwd}/.karaf")
        karaf.include_bindings = include_bindings
        karaf.include_jsondb = include_jsondb
        karaf.private_confdir = private_confdir
        karaf.use_root_instance = use_root_instance
        main = karaf.launch

        # Ensure DefaultScriptScopeProvider has registered before loading the DSL.
        karaf.send(:wait) do |continue|
          karaf.send(
            :wait_for_service,
            "org.openhab.core.automation.module.script.ScriptExtensionProvider",
            filter: "(component.name=org.openhab.core.automation.module.script" \
                    ".internal.defaultscope.DefaultScriptScopeProvider)"
          ) { continue.call }
        end

        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
        until (ir = $se&.get("ir"))
          break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          karaf.send(:set_jruby_script_presets) unless $se
          java.lang.Thread.sleep(100)
        end

        raise "ScriptExtensionManager was not available before loading openhab/dsl" unless $se
        raise "$ir was not populated by the default script scope before loading openhab/dsl" unless ir

        prepare_runtime

        rs = OSGi.service("org.openhab.core.service.ReadyService")

        # Wait for model loading (20), state restoration (30), and the rule engine (50).
        [org.openhab.core.service.StartLevelService::STARTLEVEL_MODEL,
         org.openhab.core.service.StartLevelService::STARTLEVEL_STATES,
         org.openhab.core.service.StartLevelService::STARTLEVEL_RULEENGINE].each do |level|
          filter = org.openhab.core.service.ReadyMarkerFilter.new
                      .with_type(org.openhab.core.service.StartLevelService::STARTLEVEL_MARKER_TYPE)
                      .with_identifier(level.to_s)

          karaf.send(:wait) do |continue|
            rs.register_tracker(org.openhab.core.service.ReadyService::ReadyTracker.impl { continue.call }, filter)
          end
        end

        # openHAB 5.2.0.M5+ can leave RuleEngineImpl.started false in the rspec
        # harness even after the rule-engine startlevel marker is reached.
        # Force it on so RuleEngineImpl.runRule won't drop triggered events.
        rule_manager = OSGi.service("org.openhab.core.automation.RuleManager")
        rule_manager.class.field_accessor :started
        rule_manager.started = true unless rule_manager.started

        load_storage_based_type_providers

        # RSpec additions
        require_relative "suspend_rules"

        if defined?(::RSpec)
          ::RSpec.configure do |config|
            config.include OpenHAB::DSL
          end
        end
        main
      rescue Exception => e
        puts e.inspect
        puts e.backtrace
        raise
      end

      # @!visibility private
      def attach_runtime
        require "openhab/osgi"
        OSGi.instance_variable_set(:@bundle, OpenHAB::Thermos.context.fetch("framework"))
        OSGi.instance_variable_set(:@bundle_context, OpenHAB::Thermos.context.fetch("framework").bundle_context)
        require_relative "jruby"
        OSGi.bundle_context.bundles.each do |bundle|
          next if bundle.bundle_id.zero? || bundle.symbolic_name == "org.apache.aries.javax.jax.rs-api"
          next unless [org.osgi.framework.Bundle::ACTIVE, org.osgi.framework.Bundle::RESOLVED].include?(bundle.state)

          ::JRuby.runtime.instance_config.add_loader(JRuby::OSGiBundleClassLoader.new(bundle, isolated: true))
        end
        prepare_runtime
        require_relative "mocks/cron_scheduler"
        timer_factory = OSGi.service(
          "org.openhab.core.automation.handler.ModuleHandlerFactory",
          filter: "(component.name=org.openhab.core.automation.internal.module.handler.TimerModuleHandlerFactory)"
        )
        field = timer_factory.class.java_class.declared_field(:scheduler)
        field.accessible = true
        field.set(timer_factory, Mocks::CronScheduler.new(OpenHAB::Thermos.context.fetch("scheduler")))
        Core::ScriptHandlingCallbacks.script_unloaded_hooks[1000] << proc do
          Mocks::CronScheduler.schedules.to_a.each { |schedule| schedule.cancel(true) }
        end
        require_relative "suspend_rules"
        ::RSpec.configure { |config| config.include OpenHAB::DSL }
      end

      # @!visibility private
      def prepare_runtime
        require "openhab/dsl"

        require_relative "mocks/persistence_service"
        require_relative "mocks/thing_actions"
        require_relative "mocks/timer"

        # override several DSL methods
        require_relative "openhab/core/items/proxy"
        require_relative "openhab/core/things/proxy"
        require_relative "openhab/core/actions"

        ps = Mocks::PersistenceService.instance
        persistence_bundle = org.osgi.framework.FrameworkUtil
                                .get_bundle(org.openhab.core.persistence.PersistenceService.java_class)
        properties = java.util.Hashtable.new
        attached = defined?(OpenHAB::Thermos.context) && OpenHAB::Thermos.context
        properties.put(org.osgi.framework.Constants::SERVICE_RANKING, 100.to_java(:int)) if attached
        registration = persistence_bundle.bundle_context.register_service(
          org.openhab.core.persistence.PersistenceService.java_class, ps, properties
        )
        return unless attached

        Core::ScriptHandlingCallbacks.script_unloaded_hooks[0] << proc { registration.unregister }
      end

      # @!visibility private
      def load_storage_based_type_providers
        ast = org.openhab.core.thing.binding.AbstractStorageBasedTypeProvider
        ast_bundle = org.osgi.framework.FrameworkUtil.get_bundle(ast.java_class)
        storage_service = OSGi.service("org.openhab.core.storage.StorageService")
        require_relative "mocks/abstract_storage_based_type_provider_wrapped_storage_service"

        OSGi.bundle_context.bundles.each do |bundle|
          OSGi.service_component_classes(bundle)
              .select { |klass, _services| klass.ancestors.include?(ast.java_class) }
              .each do |klass, services|
            new_ast_klass = Class.new(ast)
            new_ast_klass.become_java!
            wrapped_storage_service = Mocks::AbstractStorageBasedTypeProviderWrappedStorageService
                                      .new(storage_service,
                                           new_ast_klass.java_class,
                                           klass)
            new_ast = new_ast_klass.new(wrapped_storage_service)

            # A binding may advertise services that the generic replacement does not implement.
            services = services.select { |service| bundle.load_class(service).is_instance(new_ast) }
            OSGi.register_service(new_ast, *services, bundle: ast_bundle)
          end
        end
      end

      #
      # Load all Ruby rules in the config/automation directory
      #
      # This method is normally called by RSpec hooks.
      #
      # @return [void]
      #
      def load_rules
        automation_paths = Array(::RSpec.configuration.openhab_automation_search_paths)

        lib_dirs = rubylib_dirs.map { |d| File.join(d, "") }
        lib_dirs << File.join(gem_home, "")

        SuspendRules.suspend_rules do
          files = {}
          automation_paths.each do |path|
            prefix = File.join(path, "")
            Dir["#{prefix}**/*.rb"].each do |file|
              next if lib_dirs.any? { |lib| file.start_with?(lib) }

              # Later search paths override matching paths relative to the base directory.
              files[file.delete_prefix(prefix)] = file
            end
          end
          excluded = Array(::RSpec.configuration.openhab_automation_exclude_paths)
          files.reject! do |relative, _file|
            excluded.any? do |path|
              path = path.to_s.delete_suffix("/")
              relative == path || relative.start_with?("#{path}/")
            end
          end
          files.values.sort_by { |f| [get_start_level(f), f] }.each do |f|
            load_rule_file(f)
          rescue Exception => e
            warn "Failed loading #{f}: #{e.inspect}"
            warn e.backtrace
          end
        end
      end

      #
      # Load a rule once, using a path relative to an automation search path.
      # Later search paths take precedence, just as with {#load_rules}.
      # Explicit loading ignores `openhab_automation_exclude_paths`.
      #
      # @param [String] path relative filename, including the .rb extension
      # @return [true, false] whether the file was loaded
      # @raise [ArgumentError] if the path is absolute or escapes a search path
      # @raise [LoadError] if the file cannot be found
      #
      def load_rule(path)
        path = path.to_s
        if path.empty? || path.start_with?("/") || path.split("/").include?("..")
          raise ArgumentError, "Expected a path relative to an automation search path"
        end

        paths = Array(::RSpec.configuration.openhab_automation_search_paths)
        files = paths.reverse.map { |base| File.join(base, path) }
        file = files.find { |candidate| File.file?(candidate) }
        raise LoadError, "Cannot find rule #{path.inspect} in automation search paths" unless file

        SuspendRules.suspend_rules { load_rule_file(file) }
      end

      #
      # Load all Ruby transformations in the config/transform directory
      #
      # Since Ruby transformations must end with the .script extension, you must include
      # an Emacs modeline comment (`# -*- mode: ruby -*-`) in your script for it to be
      # recognized.
      #
      # This method is normally called by RSpec hooks.
      #
      # @return [void]
      #
      def load_transforms
        transform_path = "#{org.openhab.core.OpenHAB.config_folder}/transform"
        Dir["#{transform_path}/**/*.script"].each do |filename|
          script = File.read(filename)
          next unless ruby_file?(script)

          filename.slice!(0..transform_path.length)
          dir = File.dirname(filename)
          modules = (dir == ".") ? [] : moduleize(dir)
          basename = File.basename(filename)
          method = basename[0...-7]
          modules << method
          Transform.add_script(modules, script)
        end
      end

      #
      # Install an openHAB addon
      #
      # @param [String] addon_id The addon id, such as "binding-mqtt"
      # @param [true,false] wait Wait until OSGi has confirmed the bundle is installed and running before returning.
      # @param [String,Array<String>] ready_markers Array of ready marker types to wait for.
      #   The addon's bundle id is used as the identifier.
      # @return [void]
      #
      def install_addon(addon_id, wait: true, ready_markers: nil)
        service_filter = "(component.name=org.openhab.core.karafaddons)"
        addon_service = OSGi.service("org.openhab.core.addon.AddonService", filter: service_filter)
        addon_service.install(addon_id)
        return unless wait

        addon = nil
        loop do
          addon = addon_service.get_addon(addon_id, nil)
          break if addon.installed?

          sleep 0.25
        end

        return unless ready_markers

        package_id = addon.logger_packages.first

        ready_markers = Array(ready_markers).map do |marker|
          case marker
          when String
            org.openhab.core.service.ReadyMarker.new(marker, package_id)
          else
            marker
          end
        end

        rs = OSGi.service("org.openhab.core.service.ReadyService")
        loop do
          break if ready_markers.all? { |rm| rs.ready?(rm) }

          sleep 0.25
        end
      end

      #
      # Provide the actions of a thing, as its binding's thing handler would.
      #
      # The mock thing handlers have no actions, so `thing.actions(scope)` is `nil`, and calling an
      # action on the thing raises `NoMethodError`, until a spec registers an object here. Actions
      # registered this way are removed after each example.
      #
      # @param [Thing] thing The thing, which must have a handler (be initialized).
      # @param [Object] actions The object to receive the action calls, such as an `instance_double`.
      # @param [String] scope The actions scope, which is the thing's binding id unless the binding
      #   declares another (see the `ThingActionsScope` of its actions class).
      # @return [Object] `actions`
      #
      # @example
      #   clock = things["mqtt:awtrix-ng-clock:broker:office"]
      #   actions = mock_thing_actions(clock, double, scope: "mqtt.awtrixlight")
      #   expect(actions).to receive(:activate_indicator).with(1, "#FF0000")
      #   clock.actions("mqtt.awtrixlight").activate_indicator(1, "#FF0000")
      #
      def mock_thing_actions(thing, actions, scope: thing.uid.binding_id)
        Mocks::ThingActions.register(thing, actions, scope)
      end

      # @return [String] The filename of the openHAB log.
      def log_file
        "#{java.lang.System.get_property("openhab.logdir", nil)}/openhab.log"
      end

      #
      # @return [Array<String>] The log lines since this spec started.
      #
      # @example
      #   it "logs" do
      #     logger.trace("log line")
      #     expect(spec_log_lines).to include(match(/TRACE.*log line/))
      #   end
      #
      def spec_log_lines
        lines = []

        # Give the underlying Log4j file channel up to ~50ms to flush its buffer to disk
        5.times do
          lines = File.open(log_file, "rb") do |f|
            f.seek(@log_index) if @log_index
            f.read.split("\n")
          end

          # If we read lines, break early. If it's still empty, yield execution to the
          # JVM thread scheduler so the file appender thread can finish flushing.
          break unless lines.empty?

          sleep 0.01
        end

        lines
      end

      private

      def load_rule_file(file)
        loaded = Helpers.instance_variable_get(:@loaded_rule_files) ||
                 Helpers.instance_variable_set(:@loaded_rule_files, {})
        key = File.expand_path(file)
        return false if loaded[key]

        logger.info { "Loading script '#{key}'" }
        DSL::ThreadLocal.thread_local(**DSL::ThreadLocal.persist) { load file }
        loaded[key] = true
      end

      def jrubyscripting_config
        ca = OSGi.service("org.osgi.service.cm.ConfigurationAdmin")
        ca.get_configuration("org.openhab.automation.jrubyscripting", nil)&.properties
      end

      def gem_home
        gem_home = jrubyscripting_config&.get("gem_home")
        return "#{org.openhab.core.OpenHAB.config_folder}/automation/ruby/.gem" unless gem_home

        # strip everything after the first {
        gem_home.split("{", 2).first
      end

      def rubylib_dirs
        jrubyscripting_config&.get("rubylib")&.split(File::PATH_SEPARATOR) ||
          ["#{org.openhab.core.OpenHAB.config_folder}/automation/ruby/lib"]
      end

      def get_start_level(file)
        return ($1 || $2).to_i if file =~ %r{/sl(\d{2})/|\.sl(\d{2})\.[^/.]+$}

        50
      end

      EMACS_MODELINE_REGEXP = /# -\*-(.+)-\*-/
      private_constant :EMACS_MODELINE_REGEXP

      def parse_emacs_modeline(line)
        line[EMACS_MODELINE_REGEXP, 1]
          &.split(";")
          &.to_h do |l|
            l.strip
             .split(":", 2)
             .map(&:strip)
             .tap { |a| a[1] ||= nil }
          end
      end

      def ruby_file?(script)
        # check the first 1KB for an emacs magic comment
        script[0..1024].split("\n").any? { |line| parse_emacs_modeline(line)&.dig("mode") == "ruby" }
      end

      def moduleize(term)
        term
          .sub(/^[a-z\d]*/, &:capitalize)
          .gsub(%r{(?:_|(/))([a-z\d]*)}) { "#{$1}#{$2.capitalize}" }
          .split("/")
      end
    end

    if defined?(::RSpec)
      ::RSpec.configure do |config|
        config.include Helpers
      end
    end
  end
end
