# frozen_string_literal: true

# engine_metadata (dialect `engine_metadata_field`): the accumulator
# captures the engine's runtime-metadata object from the reply chunk the
# dialect names, onto the final Message — string keys kept, last-wins,
# gated by the dialect (the default arm captures nothing). The field is
# response-side ONLY: request bytes never carry it (§14), replay
# normalization preserves it like usage, and to_h/from_h round-trip it.
require "fast/completions"

RSpec.describe "engine_metadata capture" do
  def model(dialect_name = :tensorfold)
    Fast::Completions::Model.new(
      id: "tf-qwen3.8-flash-next-4bit", reasoning: true, context_window: 262_144,
      max_tokens: 32_768, dialect: dialect_name, provider: "tf-qwen3.8-flash-next",
    )
  end

  # The wire shape TensorFold writes on the stream's finish chunk
  # (openai.zig `extras` → reply.runtime; kept_tool_calls per
  # openai_calls.zig, written when the reply kept envelopes as content).
  def finish_chunk(metadata = {"kept_tool_calls" => {"unoffered" => 1, "malformed" => 0,
                                                    "unoffered_names" => ["edges_placeholder"]}})
    {
      "id" => "chatcmpl-abe3afa81f7e61b42d12a8bb7b389782",
      "object" => "chat.completion.chunk",
      "created" => 1_765_000_000,
      "model" => "tf-qwen3.8-flash-next-4bit",
      "choices" => [{"index" => 0, "delta" => {}, "finish_reason" => "stop"}],
      "tensorfold" => metadata,
    }
  end

  def accumulate(chunks, dialect_name)
    accumulator = Fast::Completions::Protocol::StreamAccumulator.new(model(dialect_name), model(dialect_name).dialect)
    chunks.each { |chunk| accumulator.consume(chunk) }
    accumulator.finish
    accumulator.partial
  end

  it "captures the named field's Hash onto the final Message with a capturing dialect" do
    text = {"choices" => [{"index" => 0, "delta" => {"content" => "hi"}}]}
    message = accumulate([text, finish_chunk], :tensorfold)
    expect(message.engine_metadata).to eq(
      "kept_tool_calls" => {"unoffered" => 1, "malformed" => 0, "unoffered_names" => ["edges_placeholder"]},
    )
  end

  it "captures before the choices early-return: a metadata-only payload (no choices) still captures" do
    message = accumulate([{"tensorfold" => {"cache" => {"hits" => 3}}}], :tensorfold)
    expect(message.engine_metadata).to eq("cache" => {"hits" => 3})
  end

  it "last-wins across chunks; non-Hash values are ignored" do
    chunks = [
      {"tensorfold" => {"first" => true}, "choices" => [{"index" => 0, "delta" => {"content" => "a"}}]},
      {"tensorfold" => "not-a-hash", "choices" => [{"index" => 0, "delta" => {"content" => "b"}}]},
      finish_chunk({"second" => true}),
    ]
    message = accumulate(chunks, :tensorfold)
    expect(message.engine_metadata).to eq("second" => true)
  end

  it "captures nothing without the dialect (the default arm drops the object like any unknown key)" do
    message = accumulate([finish_chunk], nil)
    expect(message.engine_metadata).to be_nil
  end

  it "is metadata ONLY: the request wire never carries it (build_request output has no such key)" do
    request = Fast::Completions::Protocol.build_request(
      model: model(:tensorfold), messages: [Fast::Completions::Message.user("hi")],
    )
    expect(request).not_to have_key(:engine_metadata)
    expect(request).not_to have_key(:tensorfold)
  end

  it "to_h/from_h round-trips it; deep_dup isolates the stored copy" do
    message = accumulate([finish_chunk], :tensorfold)
    round = Fast::Completions::Message.from_h(message.to_h)
    expect(round.engine_metadata).to eq(message.engine_metadata)
    expect(round.engine_metadata).not_to equal(message.engine_metadata)

    # the round-tripped copy's metadata is consumer-mutable without aliasing
    round.engine_metadata["kept_tool_calls"]["unoffered"] = 99
    expect(message.engine_metadata["kept_tool_calls"]["unoffered"]).to eq(1)
  end

  it "replay normalization (Codec.normalize) preserves it like usage" do
    message = accumulate([finish_chunk], :tensorfold)
    normalized = Fast::Completions::Codec.normalize([Fast::Completions::Message.user("hi"), message], model(:tensorfold))
    assistant = normalized.last
    expect(assistant.engine_metadata).to eq(message.engine_metadata)
  end

  it "replayed assistant history never re-sends it on the wire (to_wire_messages ignores it)" do
    message = accumulate([finish_chunk], :tensorfold)
    wire = Fast::Completions::Codec.to_wire_messages(nil, [message], model(:tensorfold),
      model(:tensorfold).dialect)
    expect(JSON.generate(wire)).not_to include("engine_metadata")
    expect(JSON.generate(wire)).not_to include("tensorfold")
  end
end
