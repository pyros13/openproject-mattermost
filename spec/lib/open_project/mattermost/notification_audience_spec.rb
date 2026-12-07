# frozen_string_literal: true

require "spec_helper"
require "ostruct"
require_relative "../../../lib/open_project/mattermost/recipients"
require_relative "../../../lib/open_project/mattermost/notification_audience"
require_relative "../../../lib/open_project/mattermost/inbound"

RSpec.describe OpenProject::Mattermost::NotificationAudience do
  let(:assignee) { OpenStruct.new(id: 2, login: "luca") }
  let(:member) { OpenStruct.new(id: 8, login: "north") }
  let(:work_package) { OpenStruct.new(id: 10, assigned_to: assignee, watchers: [], members: []) }

  def journal(user_id:, notes: nil, details: {}, version: 2)
    OpenStruct.new(user_id: user_id, user: OpenStruct.new(id: user_id), notes: notes, details: details, version: version)
  end

  it "keeps the assignee when that setting is on" do
    row = described_class::DEFAULT
    comment = journal(user_id: 1, notes: "hello")
    expect(described_class.allow?(assignee, work_package, comment, row)).to be true
  end

  it "drops a project member who only has the participating defaults on a comment" do
    comment = journal(user_id: 1, notes: "hello")
    expect(described_class.allow?(member, work_package, comment, described_class::DEFAULT)).to be false
  end

  it "keeps anyone who enabled comments" do
    comment = journal(user_id: 1, notes: "hello")
    expect(described_class.allow?(member, work_package, comment, setting = described_class::DEFAULT.merge("work_package_commented" => true))).to be true
  end

  it "still includes the assignee who made the change so their card updates" do
    comment = journal(user_id: 2, notes: "hello")
    expect(described_class.allow?(assignee, work_package, comment, described_class::DEFAULT)).to be true
  end

  it "sends the opening card to the task creator" do
    creator = OpenStruct.new(id: 3, login: "maya")
    wp = OpenStruct.new(id: 10, author: creator, assigned_to: assignee, watchers: [], members: [])
    created = journal(user_id: 3, version: 1)
    expect(described_class.allow?(creator, wp, created, described_class::DEFAULT)).to be true
  end

  it "sends later changes to the owner who is a watcher by default" do
    creator = OpenStruct.new(id: 3, login: "maya")
    wp = OpenStruct.new(id: 10, author: creator, assigned_to: assignee, watchers: [], members: [])
    change = journal(user_id: 9, details: { "status_id" => [1, 2] })
    expect(described_class.allow?(creator, wp, change, described_class::DEFAULT)).to be true
  end

  it "keeps a status watcher only when processed is enabled" do
    change = journal(user_id: 1, details: { "status_id" => [1, 2] })
    expect(described_class.allow?(member, work_package, change, described_class::DEFAULT)).to be false
    setting = described_class::DEFAULT.merge("work_package_processed" => true)
    expect(described_class.allow?(member, work_package, change, setting)).to be true
  end
end

RSpec.describe OpenProject::Mattermost::Inbound do
  let(:journal) { OpenStruct.new(user_id: 1, user: OpenStruct.new(id: 1, login: "maya")) }

  def dest(kind, channel_id, op_user_id)
    OpenStruct.new(kind: kind, channel_id: channel_id, op_user_id: op_user_id, username: "maya")
  end

  it "does not post a reply back into the thread it was typed in" do
    inbound = OpenStruct.new(channel_id: "dm-1")
    author = dest("dm", "dm-1", 1)
    other = dest("dm", "dm-2", 2)
    other.username = "luca"
    expect(described_class.echo?(author, journal, inbound)).to be true
    expect(described_class.echo?(other, journal, inbound)).to be false
    expect(described_class.author_destination?(author, journal)).to be true
    expect(described_class.author_destination?(other, journal)).to be false
  end

  it "still delivers a status change to the person who made it" do
    author = dest("dm", "dm-1", 1)
    expect(described_class.echo?(author, journal, nil)).to be false
    expect(described_class.author_destination?(author, journal)).to be true
  end

  it "does not echo a channel reply into the same channel, but still reaches other DMs" do
    inbound = OpenStruct.new(channel_id: "town-square")
    channel = dest("group", "town-square", nil)
    other = dest("dm", "dm-2", 2)
    other.username = "luca"
    expect(described_class.echo?(channel, journal, inbound)).to be true
    expect(described_class.echo?(other, journal, inbound)).to be false
  end
end
