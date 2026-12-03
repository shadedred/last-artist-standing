# frozen_string_literal: true

# Characterization specs for comments on submissions and forum threads
# (nested under /submissions/:id/comments and /forums/threads/:id/comments).
RSpec.describe 'Comments' do
  let(:artist) { create(:user, name: 'artist-c') }
  let(:commenter) { create(:user, name: 'commenter', highest_level: 3) }
  let(:submission) { create(:submission, user: artist, title: 'Moon', commentable: true) }
  let(:board) { create(:board) }
  let(:discussion) { create(:discussion, user: artist, board: board, title: 'Chat') }

  def post_comment(path, body, extra = {}, headers: {})
    post path, params: { comment: { body: body }.merge(extra) }, headers: headers
  end

  def sub_comments_path(sub = submission)
    "/submissions/#{sub.id}/comments"
  end

  def thread_comments_path(disc = discussion)
    "/forums/threads/#{disc.id}/comments"
  end

  describe 'POST /submissions/:id/comments' do
    it 'requires login' do
      expect { post_comment(sub_comments_path, 'hi') }.not_to change(Comment, :count)
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'requires a verified account (even with enough level)' do
      log_in_as(create(:user, verified: false, highest_level: 9))
      expect { post_comment(sub_comments_path, 'hi') }.not_to change(Comment, :count)
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('verify your email address')
    end

    it 'redirects back with an error for users below level 3' do
      log_in_as(create(:user, highest_level: 2))
      expect do
        post_comment(sub_comments_path, 'hi', {}, headers: { 'Referer' => 'http://www.example.com/somewhere' })
      end.not_to change(Comment, :count)
      expect(response).to redirect_to('http://www.example.com/somewhere')
      expect(flash[:error]).to match(/\AYou must have achieved DAD level 3\s+to write comments\.\z/)
    end

    it 'falls back to / without a Referer' do
      log_in_as(create(:user, highest_level: 0))
      post_comment(sub_comments_path, 'hi')
      expect(response).to redirect_to('/')
    end

    it 'lets the artist comment on their own submission regardless of level' do
      log_in_as(artist)
      expect { post_comment(sub_comments_path, 'thanks all') }.to change(Comment, :count).by(1)
      expect(flash[:success]).to eq('Comment posted successfully!')
      expect(Notification.count).to eq(0)
    end

    it 'refuses when the artist has locked comments' do
      submission.update!(commentable: false)
      log_in_as(commenter)
      expect { post_comment(sub_comments_path, 'hi') }.not_to change(Comment, :count)
      expect(response).to redirect_to('/')
      expect(flash[:error]).to eq('The artist has locked comments for this submission.')
    end

    it 'treats a nil commentable as locked' do
      submission.update_column(:commentable, nil)
      log_in_as(commenter)
      expect { post_comment(sub_comments_path, 'hi') }.not_to change(Comment, :count)
      expect(flash[:error]).to eq('The artist has locked comments for this submission.')
    end

    it 'refuses banned users via can_be_commented_on_by (before ensure_unbanned)' do
      create(:site_ban, user: commenter)
      log_in_as(commenter)
      expect { post_comment(sub_comments_path, 'hi') }.not_to change(Comment, :count)
      expect(response).to redirect_to('/')
      expect(flash[:error]).to eq('You have an active ban until Jul 25.')
    end

    it 'renders 404 for a missing submission' do
      log_in_as(commenter)
      # FIXED BUG (upgrade): render_not_found used Rails.root.join('/public/404.html'), an absolute
      # path that raised ArgumentError (500). It now serves public/404.html with a 404.
      post_comment('/submissions/999999/comments', 'hi')
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("The page you were looking for doesn't exist.")
    end

    context 'as an eligible commenter' do
      before { log_in_as(commenter) }

      it 'creates the comment, squeezes spaces, increments num_comments and notifies the artist' do
        expect do
          post_comment(sub_comments_path, "  hello    there \n\n  friend  ", {},
                       headers: { 'Referer' => "http://www.example.com/submissions/#{submission.id}" })
        end.to change(Comment, :count).by(1)

        comment = Comment.last
        expect(response).to redirect_to("http://www.example.com/submissions/#{submission.id}")
        expect(flash[:success]).to eq('Comment posted successfully!')
        expect(comment.body).to eq("hello there \n\n friend")
        expect(comment.user_id).to eq(commenter.id)
        expect(comment.source).to eq(submission)
        expect(comment.anonymous).to be(false)
        expect(submission.reload.num_comments).to eq(1)

        expect(Notification.count).to eq(1)
        n = Notification.last
        expect(n.user_id).to eq(artist.id)
        expect(n.body).to eq("commenter has commented on your submission Moon (ID: #{submission.id}).")
        expect(n.source).to eq(comment)
        expect(n.read_at).to be_nil
        expect(n.url).to eq("http://www.example.com/submissions/#{submission.id}##{comment.id}")
      end

      it 'uses Untitled and the display name in notifications' do
        commenter.update_retain_password(display_name: 'Fancy Name')
        untitled = create(:submission, user: artist, commentable: true)
        post_comment(sub_comments_path(untitled), 'x')
        expect(Notification.last.body)
          .to eq("Fancy Name has commented on your submission Untitled (ID: #{untitled.id}).")
      end

      it 'notifies other distinct commenters (including soft deleted ones) but not the poster or artist twice' do
        other = create(:user, name: 'other')
        hidden = create(:user, name: 'hidden')
        create(:comment, source: submission, user: other)
        create(:comment, source: submission, user: other)
        create(:comment, source: submission, user: hidden, soft_deleted: true)
        create(:comment, source: submission, user: artist)
        create(:comment, source: submission, user: commenter)

        post_comment(sub_comments_path, 'again')
        comment = Comment.last

        notes = Notification.where(source: comment).order(:user_id)
        expect(notes.map(&:user_id)).to contain_exactly(artist.id, other.id, hidden.id)
        expect(notes.find_by(user: other).body)
          .to eq("commenter has also commented on submission Moon (ID: #{submission.id}).")
        expect(notes.find_by(user: artist).body)
          .to eq("commenter has commented on your submission Moon (ID: #{submission.id}).")
        expect(notes.map(&:url).uniq).to eq(["http://www.example.com/submissions/#{submission.id}##{comment.id}"])
      end

      it 'notifies other commenters but not the artist when the artist comments' do
        create(:comment, source: submission, user: commenter)
        log_in_as(artist)
        post_comment(sub_comments_path, 'reply')
        expect(Notification.pluck(:user_id)).to eq([commenter.id])
        expect(Notification.last.body).to eq("artist-c has also commented on submission Moon (ID: #{submission.id}).")
      end

      it 'forces anonymous=false when the submission does not allow anon' do
        post_comment(sub_comments_path, 'x', { anonymous: '1' })
        expect(Comment.last.anonymous).to be(false)
        expect(Notification.last.body).to start_with('commenter has commented')
      end

      it 'allows anonymous comments when allow_anon is set and hides the name in notifications' do
        submission.update!(allow_anon: true)
        post_comment(sub_comments_path, 'x', { anonymous: '1' })
        expect(Comment.last.anonymous).to be(true)
        expect(Notification.last.body).to eq("Anonymous has commented on your submission Moon (ID: #{submission.id}).")
      end

      it 'shows Anonymous on the submission page' do
        submission.update!(allow_anon: true)
        post_comment(sub_comments_path, 'secret words', { anonymous: '1' })
        log_in_as(create(:user))
        get "/submissions/#{submission.id}"
        expect(page_text).to include('Anonymous')
        expect(page_text).to include('secret words')
        expect(page_text).not_to include('commenter')
      end

      it 'ignores a user_id param' do
        post_comment(sub_comments_path, 'x', { user_id: artist.id })
        expect(Comment.last.user_id).to eq(commenter.id)
      end

      it 'redirects back with an error for a blank (or all-space) body' do
        expect do
          post_comment(sub_comments_path, '    ', {}, headers: { 'Referer' => 'http://www.example.com/x' })
        end.not_to change(Comment, :count)
        expect(response).to redirect_to('http://www.example.com/x')
        expect(flash[:error]).to eq("Comment failed to post: Body can't be blank")
        expect(submission.reload.num_comments).to eq(0)
      end

      it 'rejects bodies over 2000 characters' do
        post_comment(sub_comments_path, 'a' * 2001)
        expect(Comment.count).to eq(0)
        expect(flash[:error]).to eq('Comment failed to post: Body is too long (maximum is 2000 characters)')
      end

      it 'crashes when the body param is missing' do
        # PINNED BUG: comment_params without :body leaves body nil and `nil.gsub` raises.
        expect { post sub_comments_path, params: { comment: { anonymous: '0' } } }.to raise_error(NoMethodError)
      end

      it 'raises ParameterMissing without a comment param' do
        expect { post sub_comments_path, params: {} }.to raise_error(ActionController::ParameterMissing)
      end

      it 'lets users comment on soft-deleted or unapproved submissions' do
        submission.update!(soft_deleted: true, approved: false)
        expect { post_comment(sub_comments_path, 'x') }.to change(Comment, :count).by(1)
      end

      it 'shows the comment on the submission page' do
        post_comment(sub_comments_path, 'a **nice** one')
        get "/submissions/#{submission.id}"
        expect(response.body).to include('<strong>nice</strong>')
        expect(page_text).to include("No. #{Comment.last.id}")
      end
    end
  end

  describe 'POST /forums/threads/:id/comments' do
    it 'creates a comment without touching num_comments or sending notifications' do
      create(:comment, source: discussion, user: create(:user))
      log_in_as(commenter)
      expect { post_comment(thread_comments_path, 'thread   reply') }.to change(Comment, :count).by(1)
      expect(response).to redirect_to('/')
      expect(flash[:success]).to eq('Comment posted successfully!')
      expect(Comment.last.body).to eq('thread reply')
      expect(Comment.last.source).to eq(discussion)
      expect(Notification.count).to eq(0)
    end

    it 'refuses on a locked thread' do
      discussion.update!(locked: true)
      log_in_as(commenter)
      expect { post_comment(thread_comments_path, 'x') }.not_to change(Comment, :count)
      expect(flash[:error]).to eq('This thread has been locked.')
    end

    it 'lets the thread author comment regardless of level' do
      log_in_as(artist)
      expect { post_comment(thread_comments_path, 'x') }.to change(Comment, :count).by(1)
    end

    it 'refuses low level users' do
      log_in_as(create(:user))
      expect { post_comment(thread_comments_path, 'x') }.not_to change(Comment, :count)
      expect(flash[:error]).to match(/You must have achieved DAD level 3/)
    end

    it 'crashes for banned users' do
      create(:site_ban, user: commenter)
      log_in_as(commenter)
      # PINNED BUG: Discussion#can_be_commented_on_by calls date_string_short, which Discussion
      # does not include (only Submission includes PagesHelper).
      expect { post_comment(thread_comments_path, 'x') }.to raise_error(NoMethodError)
      expect(Comment.count).to eq(0)
    end

    it 'honours allow_anon on the thread' do
      log_in_as(commenter)
      post_comment(thread_comments_path, 'x', { anonymous: '1' })
      expect(Comment.last.anonymous).to be(false)
      discussion.update!(allow_anon: true)
      post_comment(thread_comments_path, 'y', { anonymous: '1' })
      expect(Comment.last.anonymous).to be(true)
    end

    it 'renders 404 for a missing thread' do
      log_in_as(commenter)
      # FIXED BUG (upgrade): render_not_found used Rails.root.join('/public/404.html'), an absolute
      # path that raised ArgumentError (500). It now serves public/404.html with a 404.
      post_comment('/forums/threads/999999/comments', 'hi')
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("The page you were looking for doesn't exist.")
    end
  end

  describe 'DELETE comments' do
    let!(:comment) { create(:comment, source: submission, user: commenter) }

    before { submission.update!(num_comments: 3) }

    it 'requires login' do
      delete "/submissions/#{submission.id}/comments/#{comment.id}"
      expect(response).to have_http_status(:forbidden)
      expect(Comment.exists?(comment.id)).to be(true)
    end

    it 'is owner only (not even the artist or a moderator)' do
      log_in_as(artist)
      delete "/submissions/#{submission.id}/comments/#{comment.id}"
      expect(response).to have_http_status(:forbidden)
      log_in_as(moderator_user)
      delete "/submissions/#{submission.id}/comments/#{comment.id}"
      expect(response).to have_http_status(:forbidden)
      expect(Comment.exists?(comment.id)).to be(true)
    end

    it 'blocks a banned owner' do
      create(:site_ban, user: commenter)
      log_in_as(commenter)
      delete "/submissions/#{submission.id}/comments/#{comment.id}"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('You cannot take this action now.')
      expect(Comment.exists?(comment.id)).to be(true)
    end

    it 'destroys the comment and its notifications, decrements num_comments and redirects back' do
      note = Notification.create!(user: artist, source: comment, body: 'x')
      log_in_as(commenter)

      delete "/submissions/#{submission.id}/comments/#{comment.id}",
             headers: { 'Referer' => "http://www.example.com/submissions/#{submission.id}" }

      expect(response).to redirect_to("http://www.example.com/submissions/#{submission.id}")
      expect(Comment.exists?(comment.id)).to be(false)
      expect(Notification.exists?(note.id)).to be(false)
      expect(submission.reload.num_comments).to eq(2)
    end

    it 'falls back to root without a Referer' do
      log_in_as(commenter)
      delete "/submissions/#{submission.id}/comments/#{comment.id}"
      expect(response).to redirect_to('/')
    end

    it 'ignores the submission id in the URL' do
      other = create(:submission, num_comments: 5)
      log_in_as(commenter)
      delete "/submissions/#{other.id}/comments/#{comment.id}"
      expect(Comment.exists?(comment.id)).to be(false)
      expect(submission.reload.num_comments).to eq(2)
      expect(other.reload.num_comments).to eq(5)
    end

    it 'deletes thread comments without counters' do
      thread_comment = create(:comment, source: discussion, user: commenter)
      log_in_as(commenter)
      delete "/forums/threads/#{discussion.id}/comments/#{thread_comment.id}"
      expect(response).to redirect_to('/')
      expect(Comment.exists?(thread_comment.id)).to be(false)
    end

    it 'renders 404 for a missing comment' do
      log_in_as(commenter)
      # FIXED BUG (upgrade): render_not_found used Rails.root.join('/public/404.html'), an absolute
      # path that raised ArgumentError (500). It now serves public/404.html with a 404.
      delete "/submissions/#{submission.id}/comments/999999"
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("The page you were looking for doesn't exist.")
    end
  end

  describe 'POST comments/:id/mod_action' do
    let!(:comment) { create(:comment, source: submission, user: commenter) }
    let(:mod) { moderator_user(name: 'the-mod') }

    def mod_comment(params, path = "/submissions/#{submission.id}/comments/#{comment.id}/mod_action")
      post path, params: params
    end

    it 'requires login' do
      mod_comment(toggle_soft_delete: '', reason: 'x')
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'is forbidden for non-moderators' do
      log_in_as(commenter)
      mod_comment(toggle_soft_delete: '', reason: 'x')
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
      expect(comment.reload.soft_deleted).to be(false)
    end

    it 'toggles soft delete with a reason and logs it' do
      log_in_as(mod)

      mod_comment(toggle_soft_delete: '', reason: 'rude')
      expect(response).to redirect_to("/submissions/#{submission.id}")
      comment.reload
      expect(comment.soft_deleted).to be(true)
      expect(comment.soft_deleted_by).to eq(mod.id)
      log = ModeratorLog.last
      expect(log.action).to eq('the-mod has soft deleted a comment made by commenter.')
      expect(log.reason).to eq('rude')
      expect(log.target).to eq(comment)

      mod_comment(toggle_soft_delete: '', reason: 'appeal')
      expect(comment.reload.soft_deleted).to be(false)
      expect(ModeratorLog.last.action).to eq('the-mod has reverted soft deletion on a comment made by commenter.')
    end

    it 'does nothing without a reason' do
      log_in_as(mod)
      expect do
        mod_comment(toggle_soft_delete: '')
        mod_comment(toggle_soft_delete: '', reason: '')
      end.not_to change(ModeratorLog, :count)
      expect(response).to redirect_to("/submissions/#{submission.id}")
      expect(comment.reload.soft_deleted).to be(false)
    end

    it 'does nothing with a reason but no action key' do
      log_in_as(mod)
      expect { mod_comment(reason: 'x') }.not_to change(ModeratorLog, :count)
      expect(response).to redirect_to("/submissions/#{submission.id}")
    end

    it 'hides soft deleted comments from normal users and shows them to moderators' do
      comment.update!(body: 'nasty words')
      log_in_as(mod)
      mod_comment(toggle_soft_delete: '', reason: 'rude')

      get "/submissions/#{submission.id}"
      expect(page_text).to include('nasty words')
      expect(page_text).to include('Removed by the-mod')

      log_in_as(create(:user))
      get "/submissions/#{submission.id}"
      expect(page_text).not_to include('nasty words')
    end

    it 'works on thread comments and redirects to the thread' do
      thread_comment = create(:comment, source: discussion, user: commenter)
      log_in_as(mod)
      mod_comment({ toggle_soft_delete: '', reason: 'x' },
                  "/forums/threads/#{discussion.id}/comments/#{thread_comment.id}/mod_action")
      expect(response).to redirect_to("/forums/threads/#{discussion.id}")
      expect(thread_comment.reload.soft_deleted).to be(true)
    end

    it 'uses the URL target for the redirect, not the comment source' do
      other = create(:submission)
      log_in_as(mod)
      mod_comment({ toggle_soft_delete: '', reason: 'x' },
                  "/submissions/#{other.id}/comments/#{comment.id}/mod_action")
      expect(response).to redirect_to("/submissions/#{other.id}")
      expect(comment.reload.soft_deleted).to be(true)
    end
  end

  describe 'unsupported comment actions' do
    let!(:comment) { create(:comment, source: submission, user: commenter) }

    it 'GET index is a 404 (no such action)' do
      as_production_errors { get "/submissions/#{submission.id}/comments" }
      expect(response).to have_http_status(:not_found)
    end

    it 'GET show is a 404 (no such action)' do
      as_production_errors { get "/submissions/#{submission.id}/comments/#{comment.id}" }
      expect(response).to have_http_status(:not_found)
    end

    it 'GET edit is a 404 (no such action)' do
      as_production_errors { get "/submissions/#{submission.id}/comments/#{comment.id}/edit" }
      expect(response).to have_http_status(:not_found)
    end

    it 'PATCH update is a 404 (no such action)' do
      as_production_errors { patch "/submissions/#{submission.id}/comments/#{comment.id}", params: { comment: { body: 'x' } } }
      expect(response).to have_http_status(:not_found)
      expect(comment.reload.body).to eq('Sample body')
    end

    it 'GET new requires login' do
      get "/submissions/#{submission.id}/comments/new"
      expect(response).to have_http_status(:forbidden)
    end

    it 'GET new crashes for a logged in user (no template)' do
      log_in_as(commenter)
      # PINNED BUG: CommentsController#new exists but there is no comments/new template.
      expect { get "/submissions/#{submission.id}/comments/new" }.to raise_error(ActionController::MissingExactTemplate)
    end

    it 'GET thread comments index is a 404 (no such action)' do
      as_production_errors { get "/forums/threads/#{discussion.id}/comments" }
      expect(response).to have_http_status(:not_found)
    end
  end
end
