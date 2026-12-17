# frozen_string_literal: true

require "jruby/core_ext"

module OpenHAB
  module RSpec
    module Mocks
      #
      # Registers Ruby objects as the `ThingActions` of a thing, the way a binding's thing handler would.
      #
      # Mock thing handlers provide no actions, so without this `thing.actions(scope)` is `nil`, which is also what
      # openHAB returns for a thing whose handler has none.
      #
      # @!visibility private
      module ThingActions
        # Forwards what openHAB doesn't ask for to the object a spec registered. The Java interface methods are in
        # {.wrapper_class} itself, because JRuby only exposes a class's own methods to Java.
        module Delegation
          # Named to avoid shadowing an action of the same name, which would never reach method_missing.
          attr_accessor :mocked_actions

          def method_missing(method, ...)
            return mocked_actions.public_send(method, ...) if mocked_actions.respond_to?(method)

            super
          end

          def respond_to_missing?(method, include_private = false)
            mocked_actions.respond_to?(method, include_private) || super
          end
        end
        private_constant :Delegation

        @wrapper_classes = {}
        @registrations = {}

        class << self
          #
          # Make `actions` answer `thing.actions(scope)`, replacing whatever was registered for that thing and scope.
          # The thing's handler at this moment is the one the actions belong to, so register again if it changes.
          #
          # @param thing [org.openhab.core.thing.Thing]
          # @param actions [Object]
          # @param scope [String]
          # @return [Object] `actions`
          #
          def register(thing, actions, scope)
            scope = scope.to_s
            handler = thing.handler
            raise ArgumentError, "#{thing.uid} has no handler, so openHAB has no actions for it" unless handler

            unregister(thing, scope)
            wrapper = wrapper_class(scope).new
            wrapper.mocked_actions = actions
            wrapper.setThingHandler(handler)
            @registrations[key(thing, scope)] =
              OSGi.register_service(wrapper, org.openhab.core.thing.binding.ThingActions)
            actions
          end

          # @return [void]
          def unregister(thing, scope)
            unregister_quietly(@registrations.delete(key(thing, scope)))
          end

          # @return [void]
          def reset
            registrations = @registrations.values
            @registrations.clear
            registrations.each { |registration| unregister_quietly(registration) }
          end

          private

          # A registration is already gone if openHAB tore its service down during the example, which must not stop the
          # rest of the cleanup.
          def unregister_quietly(registration)
            registration&.unregister
          rescue java.lang.IllegalStateException
            nil
          end

          def key(thing, scope)
            [thing.uid.to_s, scope]
          end

          # openHAB finds a thing's actions by the scope annotated on the class, so each scope needs a class of its own.
          def wrapper_class(scope)
            @wrapper_classes[scope] ||= begin
              klass = Class.new do
                include org.openhab.core.thing.binding.ThingActions
                include Delegation

                def setThingHandler(handler)
                  @thing_handler = handler
                end

                def getThingHandler
                  @thing_handler
                end
              end
              klass.add_class_annotations(org.openhab.core.thing.binding.ThingActionsScope => { "name" => scope })
              klass.become_java!
              klass
            end
          end
        end
      end
    end
  end
end
