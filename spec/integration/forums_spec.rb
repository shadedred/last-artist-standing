# frozen_string_literal: true

# Characterization specs for BoardsController (/forums) and DiscussionsController
# (/forums/threads). Time is frozen at 2022-07-15 12:00 UTC.
RSpec.describe 'Forums' do
  let!(:board) { create(:board, title: 'Mod Board', alias: 'mods', permission_level: 3) }
  let!(:open_board) { create(:board, title: 'General', alias: 'general', permission_level: ~0) }

  def doc
    Nokogiri::HTML(response.body)
  end

  def thread_rows
    doc.css('table tbody tr').map { |tr| tr.css('td').map { |td| td.text.squish } }
  end

  def comment_bodies
    doc.css('.comment-card .card-body').map { |b| b.inner_html.strip }
  end

  def thread_params(**overrides)
    {
      alias: 'general',
      discussion: { title: 'Hello Thread', nsfw_level: '1', allow_anon: '0', anonymous: '0' },
      comment: { body: 'First   post   here  ' }
    }.deep_merge(overrides)
  end

  describe 'GET /forums' do
    it 'lists boards' do
      get '/forums'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('DAD Forums', 'Mod Board', 'General')
      expect(doc.css('a').map { |a| a['href'] }).to include('/forums/mods', '/forums/general')
    end
  end

  describe 'GET /forums/:alias' do
    it 'crashes for an unknown alias' do
      # PINNED BUG: BoardsController#show uses find_by and then @board.id without a nil check.
      expect { get '/forums/nope' }.to raise_error(NoMethodError)
    end

    it 'orders pinned threads first, then by most recent reply; threads without replies last' do
      u = create(:user, name: 'poster')
      quiet = create(:discussion, board: open_board, user: u, title: 'Quiet')
      old_reply = create(:discussion, board: open_board, user: u, title: 'Old Reply')
      new_reply = create(:discussion, board: open_board, user: u, title: 'New Reply', locked: true, allow_anon: true)
      pinned = create(:discussion, board: open_board, user: u, title: 'Pinned', pinned: true, nsfw_level: 2)
      create(:discussion, board: board, user: u, title: 'Elsewhere')
      create(:comment, user: u, source: old_reply, created_at: Time.utc(2022, 7, 1))
      create(:comment, user: u, source: new_reply, created_at: Time.utc(2022, 7, 14))
      create(:comment, user: u, source: new_reply, anonymous: true, created_at: Time.utc(2022, 7, 15, 9))
      create(:comment, user: u, source: pinned, created_at: Time.utc(2022, 6, 1))

      get '/forums/general'
      expect(response).to have_http_status(:ok)
      titles = thread_rows.map { |r| r[3] }
      expect(titles).to eq(['Pinned', 'New Reply', 'Old Reply', 'Quiet'])
      expect(thread_rows.map { |r| r[4] }).to eq(%w[Questionable Safe Safe Safe])
      expect(thread_rows.map { |r| r[5] }).to eq(%w[1 2 1 0])
      expect(thread_rows[1][6]).to start_with('Anonymous at Today,')
      expect(thread_rows[3][6]).to eq('None')
      expect(thread_rows[2][6]).to start_with('poster at Jul 1, 2022,')
      expect(page_text).not_to include('Elsewhere')
      expect(doc.css('a').map { |a| a['href'] }).to include("/forums/threads/#{quiet.id}")
    end

    it 'shows the Create Thread button only to users with clearance' do
      get '/forums/mods'
      expect(page_text).not_to include('Create Thread')

      log_in_as(create(:user))
      get '/forums/mods'
      expect(page_text).not_to include('Create Thread')
      get '/forums/general'
      expect(page_text).to include('Create Thread')
      expect(doc.css('a').map { |a| a['href'] }).to include('/forums/threads/new?alias=general')

      log_in_as(moderator_user)
      get '/forums/mods'
      expect(page_text).to include('Create Thread')
    end
  end

  describe 'GET /forums/threads/:id' do
    let(:owner) { create(:user, name: 'owner') }
    let!(:discussion) { create(:discussion, board: open_board, user: owner, title: 'A Thread') }

    before do
      create(:comment, user: owner, source: discussion, body: 'opening words', created_at: Time.utc(2022, 7, 15, 1))
      create(:comment, user: owner, source: discussion, body: 'second words', created_at: Time.utc(2022, 7, 15, 2))
    end

    it 'renders for logged-out visitors with comments oldest first' do
      get "/forums/threads/#{discussion.id}"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('A Thread', 'You must be logged in to comment.')
      expect(page_text.index('opening words')).to be < page_text.index('second words')
      expect(page_text).not_to include('Pin Thread')
    end

    it 'renders with a (ignored) alias param' do
      get "/forums/threads/#{discussion.id}", params: { alias: 'mods' }
      expect(response).to have_http_status(:ok)
      # The back link always points at the thread's own board.
      expect(doc.css('a').map { |a| a['href'] }).to include('/forums/general')
    end

    it 'shows moderation controls to moderators' do
      log_in_as(moderator_user)
      get "/forums/threads/#{discussion.id}"
      expect(page_text).to include('Pin Thread', 'Lock Thread')
    end

    it 'tells locked-thread readers the thread is locked' do
      discussion.update!(locked: true)
      log_in_as(create(:user, highest_level: 5))
      get "/forums/threads/#{discussion.id}"
      expect(page_text).to include('This thread has been locked.')
    end

    it 'lets level 3 users reply, but not lower levels' do
      log_in_as(create(:user, highest_level: 2))
      get "/forums/threads/#{discussion.id}"
      expect(page_text).to include('You must have achieved DAD level 3')
      expect(page_text).not_to include('By commenting, you agree')
      log_in_as(create(:user, highest_level: 3))
      get "/forums/threads/#{discussion.id}"
      expect(page_text).to include('Reply To Thread', 'By commenting, you agree')
    end

    it 'lets the owner reply regardless of level' do
      log_in_as(owner)
      get "/forums/threads/#{discussion.id}"
      expect(page_text).to include('By commenting, you agree')
    end

    it 'raises RecordNotFound for a missing thread' do
      expect { get '/forums/threads/999999' }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe 'GET /forums/threads/new' do
    it 'requires login (with alias)' do
      get '/forums/threads/new', params: { alias: 'general' }
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Oops! Las-tan says you need to log in to do that.')
    end

    it 'requires login (without alias) before touching the board' do
      get '/forums/threads/new'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'requires a verified account' do
      log_in_as(create(:user, verified: false))
      get '/forums/threads/new', params: { alias: 'general' }
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to verify your email address')
    end

    it 'crashes without an alias when logged in' do
      log_in_as(create(:user))
      # PINNED BUG: get_board looks up params[:alias]; without it @board is nil and the
      # clearance check calls nil.permission_level.
      expect { get '/forums/threads/new' }.to raise_error(NoMethodError)
    end

    it 'renders the form for a board everyone may post to' do
      log_in_as(create(:user))
      get '/forums/threads/new', params: { alias: 'general' }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Create New Thread', 'Board:General', 'Opening Post')
      expect(doc.at_css('input[name="alias"]')['value']).to eq('general')
    end

    it 'enforces the board permission bitmask' do
      log_in_as(create(:user))
      get '/forums/threads/new', params: { alias: 'mods' }
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")

      log_in_as(moderator_user)
      get '/forums/threads/new', params: { alias: 'mods' }
      expect(response).to have_http_status(:ok)

      log_in_as(admin_user)
      get '/forums/threads/new', params: { alias: 'mods' }
      expect(response).to have_http_status(:ok)
    end

    it 'grants developers clearance only via the developer bit' do
      create(:board, title: 'Dev Board', alias: 'devs', permission_level: 4)
      log_in_as(moderator_user)
      get '/forums/threads/new', params: { alias: 'devs' }
      expect(response).to have_http_status(:forbidden)
      log_in_as(create(:user, is_developer: true))
      get '/forums/threads/new', params: { alias: 'devs' }
      expect(response).to have_http_status(:ok)
      get '/forums/threads/new', params: { alias: 'mods' }
      expect(response).to have_http_status(:forbidden)
    end

    it 'blocks banned users after the clearance check' do
      user = create(:user)
      SiteBan.create!(user: user, expiration: Date.new(2022, 8, 1), reason: 'trolling')
      log_in_as(user)
      get '/forums/threads/new', params: { alias: 'general' }
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Your ban will expire on Aug 1.', 'Reason: trolling')
    end
  end

  describe 'POST /forums/threads' do
    let(:user) { create(:user, name: 'creator') }

    before { log_in_as(user) }

    it 'creates the thread and its opening comment, squashing spaces' do
      expect { post '/forums/threads', params: thread_params }
        .to change(Discussion, :count).by(1).and change(Comment, :count).by(1)
      d = Discussion.last
      expect(response).to redirect_to("/forums/threads/#{d.id}")
      expect(d.attributes.slice('title', 'nsfw_level', 'user_id', 'board_id', 'locked', 'pinned', 'allow_anon', 'anonymous'))
        .to eq('title' => 'Hello Thread', 'nsfw_level' => 1, 'user_id' => user.id, 'board_id' => open_board.id,
               'locked' => false, 'pinned' => false, 'allow_anon' => false, 'anonymous' => false)
      c = d.comments.first
      expect(c.body).to eq('First post here')
      expect(c.user_id).to eq(user.id)
      expect(c.anonymous).to be(false)
      follow_redirect!
      expect(page_text).to include('Hello Thread', 'First post here')
    end

    it 'creates an anonymous thread when anon is allowed' do
      post '/forums/threads', params: thread_params(discussion: { allow_anon: '1', anonymous: '1' })
      d = Discussion.last
      expect(d.allow_anon).to be(true)
      expect(d.anonymous).to be(true)
      expect(d.comments.first.anonymous).to be(true)
      get '/'
      expect(page_text).to include('Anonymous created the thread Hello Thread.', 'Anonymous replied to thread Hello Thread.')
    end

    it 'ignores anonymous when anon replies are not allowed' do
      post '/forums/threads', params: thread_params(discussion: { allow_anon: '0', anonymous: '1' })
      d = Discussion.last
      expect(d.anonymous).to be(false)
      expect(d.comments.first.anonymous).to be(false)
    end

    it 're-renders the form for an invalid thread' do
      expect { post '/forums/threads', params: thread_params(discussion: { title: '' }) }
        .not_to change(Discussion, :count)
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('1 error prohibited this discussion from being created:', "Title can't be blank")
    end

    it 're-renders the form for a blank opening post' do
      expect { post '/forums/threads', params: thread_params(comment: { body: '   ' }) }
        .not_to change(Discussion, :count)
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('prohibited the opening post from being created:', "Body can't be blank")
    end

    it 'crashes when the comment has no body key' do
      # PINNED BUG: create calls @comment.body.gsub without checking for nil.
      expect { post '/forums/threads', params: thread_params.merge(comment: { other: 'x' }) }
        .to raise_error(NoMethodError)
    end

    it 'enforces clearance on create' do
      expect { post '/forums/threads', params: thread_params(alias: 'mods') }.not_to change(Discussion, :count)
      expect(response).to have_http_status(:forbidden)
    end

    it 'crashes without an alias' do
      # PINNED BUG: same nil @board as #new.
      expect { post '/forums/threads', params: thread_params.except(:alias) }.to raise_error(NoMethodError)
    end
  end

  describe 'POST /forums/threads when logged out' do
    it 'requires login' do
      post '/forums/threads', params: thread_params
      expect(response).to have_http_status(:forbidden)
      expect(Discussion.count).to eq(0)
    end
  end

  describe 'DELETE /forums/threads/:id' do
    let(:owner) { create(:user) }
    let!(:discussion) { create(:discussion, board: open_board, user: owner) }

    before { create(:comment, user: owner, source: discussion) }

    it 'requires login' do
      delete "/forums/threads/#{discussion.id}"
      expect(response).to have_http_status(:forbidden)
      expect(Discussion.exists?(discussion.id)).to be(true)
    end

    it 'forbids non-owners, even moderators' do
      log_in_as(moderator_user)
      delete "/forums/threads/#{discussion.id}"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
      expect(Discussion.exists?(discussion.id)).to be(true)
    end

    it 'lets the owner delete, removing comments and redirecting to the board' do
      log_in_as(owner)
      delete "/forums/threads/#{discussion.id}"
      expect(response).to redirect_to('/forums/general')
      expect(Discussion.exists?(discussion.id)).to be(false)
      expect(Comment.where(source_type: 'Discussion', source_id: discussion.id)).to be_empty
    end

    it 'blocks banned owners' do
      SiteBan.create!(user: owner, expiration: Date.new(2022, 8, 1), reason: 'x')
      log_in_as(owner)
      delete "/forums/threads/#{discussion.id}"
      expect(response).to have_http_status(:forbidden)
      expect(Discussion.exists?(discussion.id)).to be(true)
    end
  end

  describe 'POST /forums/threads/:id/mod_action' do
    let!(:discussion) { create(:discussion, board: open_board, title: 'Modded') }
    let(:mod) { moderator_user(name: 'moddy') }

    it 'is forbidden when logged out and for normal users' do
      post "/forums/threads/#{discussion.id}/mod_action", params: { toggle_pinned: '' }
      expect(response).to have_http_status(:forbidden)
      log_in_as(create(:user))
      post "/forums/threads/#{discussion.id}/mod_action", params: { toggle_pinned: '' }
      expect(response).to have_http_status(:forbidden)
      expect(discussion.reload.pinned).to be(false)
      expect(ModeratorLog.count).to eq(0)
    end

    it 'toggles pinned and logs' do
      log_in_as(mod)
      post "/forums/threads/#{discussion.id}/mod_action", params: { toggle_pinned: '' }
      expect(response).to redirect_to("/forums/threads/#{discussion.id}")
      expect(discussion.reload.pinned).to be(true)
      expect(ModeratorLog.last.attributes.slice('user_id', 'target_type', 'target_id', 'action', 'reason'))
        .to eq('user_id' => mod.id, 'target_type' => 'Discussion', 'target_id' => discussion.id,
               'action' => 'moddy has pinned Modded.', 'reason' => '')
      post "/forums/threads/#{discussion.id}/mod_action", params: { toggle_pinned: '' }
      expect(discussion.reload.pinned).to be(false)
      expect(ModeratorLog.last.action).to eq('moddy has unpinned Modded.')
    end

    it 'toggles locked and logs' do
      log_in_as(mod)
      post "/forums/threads/#{discussion.id}/mod_action", params: { toggle_locked: '' }
      expect(discussion.reload.locked).to be(true)
      expect(ModeratorLog.last.action).to eq('moddy has locked Modded.')
      post "/forums/threads/#{discussion.id}/mod_action", params: { toggle_locked: '' }
      expect(discussion.reload.locked).to be(false)
      expect(ModeratorLog.last.action).to eq('moddy has unlocked Modded.')
    end

    it 'does nothing but redirect without an action' do
      log_in_as(admin_user)
      post "/forums/threads/#{discussion.id}/mod_action"
      expect(response).to redirect_to("/forums/threads/#{discussion.id}")
      expect(ModeratorLog.count).to eq(0)
    end
  end

  describe 'markdown rendering of comments' do
    let(:owner) { create(:user, name: 'mdowner') }
    let!(:discussion) { create(:discussion, board: open_board, user: owner, title: 'MD') }

    def comment_html(comment)
      response.body[/id="#{comment.id}".*?<div class="card-body">(.*?)<\/div>/m, 1].strip
    end

    def show_with(body)
      c = create(:comment, user: owner, source: discussion, body: body)
      get "/forums/threads/#{discussion.id}"
      expect(response).to have_http_status(:ok)
      comment_html(c)
    end

    it 'escapes raw HTML while rendering markdown emphasis' do
      html = show_with('<script>alert(1)</script> <b>bold?</b> **real bold** _under_')
      expect(html).to include('&lt;script&gt;alert(1)&lt;/script&gt; &lt;b&gt;bold?&lt;/b&gt; <strong>real bold</strong>')
      expect(html).not_to include('<script>')
      expect(html).not_to include('<b>')
      # underline is rendered as <u> by Redcarpet but stripped by simple_format's sanitizer.
      expect(html).to include('</strong> under</p>')
    end

    it 'autolinks bare URLs and does not render images' do
      html = show_with('see https://example.com/a and ![alt](https://example.com/i.png)')
      expect(html).to include('see <a href="https://example.com/a">https://example.com/a</a> and ' \
                              '![alt](<a href="https://example.com/i.png">https://example.com/i.png</a>)')
      expect(html).not_to include('<img')
    end

    it 'does not rewrite external links when DAD_DOMAIN is unset' do
      # With DAD_DOMAIN unset the "own domain" regex is just https?:// and matches everything.
      html = show_with('go [click](https://evil.example/x) now')
      expect(html).to include('go <a href="https://evil.example/x">click</a> now')
    end

    it 'routes external links through /leaving_dad when DAD_DOMAIN is set' do
      html = with_env('DAD_DOMAIN' => 'dad.gallery') { show_with('go [click](https://evil.example/x?a=1) now') }
      expect(html).to include('go <a href="http://dad.gallery/leaving_dad?external_link=https://evil.example/x?a=1">click</a> now')
    end

    it 'misses the external link rewrite when two links share a line' do
      # PINNED BUG (no crash): the greedy \[.*\] captures across both links, so only the last
      # URL is checked; it is on-site, so the external link is left un-rewritten.
      html = with_env('DAD_DOMAIN' => 'dad.gallery') do
        show_with('[click](https://evil.example/x) [home](https://dad.gallery/help)')
      end
      expect(html).to include('<a href="https://evil.example/x">click</a> <a href="https://dad.gallery/help">home</a>')
    end

    it 'turns >> quotes into links, escapes unknown ones and renders blockquotes' do
      other = create(:comment, user: owner, source: discussion, body: 'quoted')
      sub = create(:submission)
      html = show_with(">>#{other.id} and >>999999 and >>C1 and >>S#{sub.id} and >>S999999\n> greentext\nmid > arrow")
      expect(html).to include(
        "<a href=\"/forums/threads/#{discussion.id}##{other.id}\">&gt;&gt;#{other.id}</a> and &gt;&gt;999999 and " \
        "<a href=\"/challenges/1\">&gt;&gt;C1</a> and <a href=\"/submissions/#{sub.id}\">&gt;&gt;S#{sub.id}</a> and &gt;&gt;S999999"
      )
      expect(html).to include('<blockquote>', '&gt; greentext', 'mid &gt; arrow')
    end
  end
end
