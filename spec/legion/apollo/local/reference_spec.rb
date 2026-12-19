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
    ["\xFF".b, ' ', "abc\0", 'x' * (Legion::Apollo::Local::Reference::MAX_BYTES + 1)].each do |text|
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
