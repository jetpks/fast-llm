# frozen_string_literal: true

module Fast
  module Completions
    # Dialects are DATA (D2): a closed declaration vocabulary consumed by
    # the codec arms. Nothing here is provider detection, a catalog, or a
    # base-URL constant — the consumer declares, the codec obeys (§4).
    #
    # The vocabulary is CLOSED to the 15 keys declared below. Unknown keys
    # and unknown enum values raise ArgumentError AT DECLARATION TIME —
    # fail loud, never silently mistranslate (the no-universal-translation
    # discipline).
    class Dialect
      # key => [default, allowed-values-or-nil] in canonical (to_h-stable)
      # order; nil allowed-values = free boolean.
      VOCABULARY = {
        thinking_format: [:openai, %i[openai zai deepseek].freeze],
        max_tokens_field: ["max_completion_tokens", %w[max_completion_tokens max_tokens].freeze],
        # v1.6.0 #10741 (pi openai-completions.js:1259-1265 detected
        # `supportsDeveloperRole = isOpenAI` + :890 instructionRole): the
        # developer role is OpenAI's — other hosts' chat templates reject
        # it, and every host accepts system, so the DEFAULT is false and
        # OpenAI's own API hosts declare true explicitly.
        supports_developer_role: [false, nil],
        supports_reasoning_effort: [true, nil],
        supports_store: [true, nil],
        supports_usage_in_streaming: [true, nil],
        supports_finish_reason: [true, nil],
        requires_reasoning_content_on_assistant_messages: [false, nil],
        zai_tool_stream: [false, nil],
        thinking_token_budget_field: [nil, [nil, "thinking_token_budget", "thinking_budget", "thinking_budget_tokens"].freeze],
        supports_thinking_token_budget: [false, nil],
        send_session_affinity_headers: [false, nil],
        session_affinity_format: [:openai, %i[openai openai_nosession openrouter].freeze],
        # I63 (pi detectCompat :1675): OpenAI compatibility alone does not
        # imply strict JSON-schema tool support — data, not detection.
        supports_strict_mode: [false, nil],
        # v1.6.0 #11843 (pi openai-completions.js:595-597 the `tools: []`
        # fallback + :1273 the detected default false): some hosts reject
        # a tool-history turn with no tools key; only dialects that
        # declare this true emit the empty tools array.
        requires_tools_with_tool_history: [false, nil],
        # The top-level REPLY key an engine decorates with runtime
        # metadata (TensorFold's `tensorfold` object: kept_tool_calls
        # diagnostics, cache stats). nil (default) = the accumulator
        # captures nothing; with a named field, a chunk carrying that
        # Hash has it stored on the final Message as `engine_metadata`
        # (string-keyed, last-wins — TensorFold writes it once, on the
        # finish chunk). Response-side ONLY: the field never appears in
        # a request body, so a metadata-less request's bytes are
        # unchanged (§14) and consumers that never read it are
        # unaffected.
        engine_metadata_field: [nil, [nil, "tensorfold"].freeze],
      }.freeze

      attr_reader :name

      def initialize(name = nil, **overrides)
        values = {}
        VOCABULARY.each_key { |key| values[key] = VOCABULARY[key][0] }
        overrides.each do |key, value|
          unless VOCABULARY.key?(key)
            raise ArgumentError,
              "unknown dialect key #{key.inspect}; the vocabulary is closed to #{VOCABULARY.keys.inspect}"
          end

          allowed = VOCABULARY[key][1]
          unless allowed.nil? || allowed.include?(value)
            raise ArgumentError, "invalid value #{value.inspect} for dialect key #{key.inspect}; allowed: #{allowed.inspect}"
          end

          values[key] = value
        end
        @name = name
        @values = values.freeze
        freeze
      end

      VOCABULARY.each_key do |key|
        define_method(key) { @values[key] }
      end

      # Declaration-order-stable (§4): canonical key order regardless of
      # the order the consumer declared in.
      def to_h
        @values.dup
      end

      def ==(other)
        other.is_a?(Dialect) && other.to_h == to_h
      end

      def inspect
        "#<Fast::Completions::Dialect #{(@name || :anonymous).inspect} #{to_h.inspect}>"
      end

      # The declaration DSL receiver: `thinking_format :zai`-style setters
      # validating against the same closed vocabulary (§4).
      class DSL
        Dialect::VOCABULARY.each_key do |key|
          define_method(key) { |value| @overrides[key] = value }
        end

        def initialize(name)
          @name = name
          @overrides = {}
        end

        attr_reader :name, :overrides

        def build
          Dialect.new(@name, **@overrides)
        end
      end
    end

    # The declaration registry + lookup (§4). Re-declaring a name
    # OVERRIDES — last declaration wins (documented consumer contract).
    module Dialects
      module_function

      # Declare with block DSL and/or keyword overrides; empty overrides
      # declare the all-defaults dialect (the :fireworks shape). Lookup
      # goes through Fast::Completions.dialect (the facade, §3).
      def declare(name, **overrides, &block)
        dialect =
          if block
            dsl = Dialect::DSL.new(name)
            dsl.instance_eval(&block)
            Dialect.new(name, **dsl.overrides.merge(overrides))
          else
            Dialect.new(name, **overrides)
          end
        registry[name] = dialect
      end

      def fetch(name)
        registry.fetch(name) { raise KeyError, "no dialect declared under #{name.inspect}" }
      end

      def registered
        registry.keys.freeze
      end

      # Frozen name→Dialect dup (§3 .dialects).
      def all
        registry.dup.freeze
      end

      # The plain arm: every default, thinking_format :openai (§4).
      def default
        @default ||= Dialect.new(nil).freeze
      end

      def reset! # test hook only
        @registry = nil
      end

      def registry
        @registry ||= {}
      end
    end

    # The shipped declarations, registered at require time (§4):
    # - :zai — the I46 five-key subset + pi's zai store suppression
    #   (pi openai-completions.ts detectCompat :1642-1694: zai is
    #   non-standard ⇒ no store, no developer role, max_tokens;
    #   supportsReasoningEffort re-enabled per the I46 live behavior).
    # - :deepseek — pi's deepseek detection: non-standard, max_tokens,
    #   requiresReasoningContentOnAssistantMessages.
    # - :fireworks — the empty declaration (fireworks detects nothing in
    #   pi — the plain arm).
    Dialects.declare(:zai) do
      thinking_format :zai
      zai_tool_stream true
      max_tokens_field "max_tokens"
      supports_developer_role false
      supports_reasoning_effort true
      supports_store false
      supports_strict_mode true # pi zai.json glm compat: supportsStrictMode:true
    end

    Dialects.declare(:deepseek) do
      thinking_format :deepseek
      max_tokens_field "max_tokens"
      supports_developer_role false
      supports_reasoning_effort true
      requires_reasoning_content_on_assistant_messages true
      supports_store false
    end

    Dialects.declare(:fireworks)

    # - :tensorfold — the TensorFold engine's true-OAI wire (defaults
    #   everywhere: reasoning_content streams, finish_reason, usage in
    #   streaming, max_completion_tokens) plus the one response-side
    #   letter: `engine_metadata_field "tensorfold"` so the accumulator
    #   captures the engine's runtime-metadata object onto the final
    #   Message. Its headline consumer signal is `kept_tool_calls` —
    #   tool-call envelopes the engine kept as assistant TEXT because
    #   they named a tool the request did not offer (or their markup was
    #   malformed): {"kept_tool_calls" => {"unoffered" => 1,
    #   "malformed" => 0, "unoffered_names" => ["edges_placeholder"]}}.
    #   Without the field the gem drops the object with every other
    #   unknown chunk key.
    Dialects.declare(:tensorfold) do
      engine_metadata_field "tensorfold"
    end
  end
end
