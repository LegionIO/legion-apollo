# frozen_string_literal: true

require 'spec_helper'
require 'yaml'
require 'legion/apollo/local/reference'

RSpec.describe Legion::Apollo::Local::Reference do
  let(:scope) { Digest::SHA256.hexdigest('agent-person-project') }
  let(:content) { +"# Référence\n資料の検証\n" }
  let(:sha256) { Digest::SHA256.hexdigest(content) }
  let(:grant) { approve }

  def approve(scope: self.scope, content: self.content, sha256: self.sha256, approved: true, **)
    Legion::Apollo::Local.approve_reference(scope: scope, content: content, sha256: sha256, approved: approved)
  end

  it 'requires exact affirmative approval, a scoped digest and the operator-approved revision' do
    [nil, false, 1, 'true'].each do |approval|
      expect(approve(approved: approval)).to be_nil
    end
    expect(approve(scope: 'default')).to be_nil
    expect(approve(sha256: sha256.upcase)).to be_nil
    expect(approve(content: "#{content} ")).to be_nil
  end

  it 'applies the configured byte limit to new approvals without revoking previously approved revisions' do
    Legion::Settings[:apollo][:local][:reference_max_bytes] = content.bytesize
    approved = approve
    Legion::Settings[:apollo][:local][:reference_max_bytes] = content.bytesize - 1
    expect(approve).to be_nil
    expect(approved.read(scope: scope)).to eq(content)
  end

  it 'rejects invalid limits and keeps the fixed ceiling when configured above it' do
    [0, -1, nil, '262144'].each do |invalid|
      Legion::Settings[:apollo][:local][:reference_max_bytes] = invalid
      expect(approve).to be_nil
    end
    Legion::Settings[:apollo][:local][:reference_max_bytes] = 262_145
    allowed = 'x' * 262_144
    rejected = "#{allowed}x"
    expect(approve(content: allowed, sha256: Digest::SHA256.hexdigest(allowed))).to be_a(described_class)
    expect(approve(content: rejected, sha256: Digest::SHA256.hexdigest(rejected))).to be_nil
  end

  it 'supports standalone approval without bootstrapping settings or requiring a running store' do
    Legion::Settings.reset!
    expect(Legion::Settings).not_to receive(:load)
    expect(approve).to be_a(described_class)
    expect(Legion::Settings.loader).to be_nil
  end

  it 'honors a configured limit even when the Apollo client has not merged its defaults' do
    Legion::Settings.reset!
    Legion::Settings.load
    expect(approve).to be_a(described_class)
    Legion::Settings.merge_settings(:apollo, { local: { reference_max_bytes: 1 } })
    expect(approve).to be_nil
  end

  it 'leaves partial host settings unchanged when approving before startup' do
    Legion::Settings.reset!
    Legion::Settings.merge_settings(:apollo, { local: { enabled: false } })
    expect(Legion::Settings).not_to receive(:register_library)
    expect(approve).to be_a(described_class)
    expect(Legion::Settings[:apollo]).to eq(local: { enabled: false })
  end

  it 'keeps a frozen copy and cannot be retargeted to another principal or project' do
    original = content.dup
    expect(grant).to be_frozen
    expect(grant.id).to match(/\A[0-9a-f]{64}\z/)
    other = Digest::SHA256.hexdigest('different')
    expect(grant.id).not_to eq(approve(scope: other).id)
    content.replace('new content')
    expect(grant.read(scope: scope)).to eq(original)
    expect(grant.read(scope: scope)).to be_frozen
    expect(grant.read(scope: other)).to be_nil
    expect { grant.dup }.to raise_error(TypeError)
  end

  it 'rejects excessive, control, empty or malformed bytes without trying to open a path' do
    expect(File).not_to receive(:read)
    ["\xFF".b, ' ', "abc\0", 'x' * (Legion::Apollo::Settings::MAX_REFERENCE_BYTES + 1)].each do |text|
      expect(approve(content: text, sha256: Digest::SHA256.hexdigest(text))).to be_nil
    end
  end

  it 'never ingests, retrieves, embeds, logs content or serializes a reusable capability' do
    expect(Legion::Apollo::Local).not_to receive(:ingest)
    expect(Legion::Apollo::Local).not_to receive(:query)
    expect(Legion::Apollo).not_to receive(:ingest)
    expect(grant.inspect).not_to include(content)
    expect(Legion::JSON.dump({ reference: grant })).not_to include('Référence', '資料')
    expect { Marshal.dump(grant) }.to raise_error(TypeError)
    expect { YAML.dump(grant) }.to raise_error(TypeError)
  end
end
