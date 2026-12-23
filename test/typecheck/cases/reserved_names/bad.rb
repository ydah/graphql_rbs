# typed: true
# frozen_string_literal: true

item = Api::String_.execute(FakeClient.new({})).data!.item or raise "item"
item.name.succ.abs
