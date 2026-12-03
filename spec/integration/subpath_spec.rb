# frozen_string_literal: true

# The app can be served under a sub-path (RAILS_RELATIVE_URL_ROOT, mounted via
# config.ru). Every internal link, form and asset must then carry the prefix.
RSpec.describe 'Serving under a sub-path' do
  let(:prefix) { '/dadtest' }
  let(:user) { create(:user, highest_level: 5) }

  def internal_urls
    doc = Nokogiri::HTML(response.body)
    urls = doc.css('a[href], link[href]').map { |n| n['href'] } +
           doc.css('form[action]').map { |n| n['action'] } +
           doc.css('script[src], img[src]').map { |n| n['src'] } +
           doc.css('meta[name="app-root"]').map { |n| n['content'] }
    urls.compact.reject { |u| u.start_with?('http', '//', '#', 'mailto:', 'javascript:', 'data:') || u.empty? }
  end

  def get_prefixed(path)
    get path, env: { 'SCRIPT_NAME' => prefix }
    expect(response).to have_http_status(:ok)
  end

  # Production sets these from RAILS_RELATIVE_URL_ROOT at boot.
  around do |example|
    old_root = ActionController::Base.relative_url_root
    # Version uploaders (thumb/avatar) are subclasses that may cache the setting.
    uploaders = ([ImageUploader] + ImageUploader.subclasses + ImageUploader.subclasses.flat_map(&:subclasses)).uniq
    old_bases = uploaders.to_h { |u| [u, u.base_path] }
    ActionController::Base.relative_url_root = prefix
    uploaders.each { |u| u.base_path = prefix }
    example.run
  ensure
    ActionController::Base.relative_url_root = old_root
    old_bases&.each { |u, v| u.base_path = v }
  end

  before do
    submission = create(:submission, user: user, approved: true)
    create(:comment, source: submission, user: user, body: 'hello')
    log_in_as(user)
  end

  %w[/ /submissions /challenges /forums /houses /help /about /news /find /notifications].each do |path|
    it "prefixes every internal URL on #{path}" do
      get_prefixed(path)
      offenders = internal_urls.reject { |u| u.start_with?("#{prefix}/") || u == prefix }
      expect(offenders).to be_empty, "unprefixed URLs: #{offenders.uniq.inspect}"
    end
  end

  it 'prefixes URLs on submission and user pages' do
    get_prefixed("/submissions/#{Submission.last.id}")
    expect(internal_urls.reject { |u| u.start_with?("#{prefix}/") }).to be_empty
    get_prefixed("/users/#{user.id}")
    expect(internal_urls.reject { |u| u.start_with?("#{prefix}/") }).to be_empty
  end
end
