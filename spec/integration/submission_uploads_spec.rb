# frozen_string_literal: true

# Characterization specs for creating/updating/deleting submissions with real
# multipart image uploads, and for where CarrierWave stores those files.
#
# NOTE: "next day" scenarios back-date the submission's created_at rather than
# nesting travel_to inside the harness's frozen clock (nested travel_to blocks
# behave differently between Rails 6.1 and 7.1+).
RSpec.describe 'Submission uploads' do
  let(:artist) { create(:user, name: 'uploader') }
  let(:custom) { create(:challenge, name: 'Ink Week', start_date: 2.days.ago.to_date) }

  def base_params(overrides = {})
    { drawing: png_upload, nsfw_level: '1', title: 'My Piece', description: 'desc', time: '30',
      commentable: '1', allow_anon: '0' }.merge(overrides)
  end

  def post_submission(overrides = {}, extra = {}, path = '/submissions')
    post path, params: { submission: base_params(overrides) }.merge(extra)
  end

  def stored_path(sub, file = 'lastan_1.png')
    Rails.root.join('public', 'submissions', sub.user.name, 'drawing', sub.id.to_s, file)
  end

  describe 'POST /submissions' do
    it 'requires login' do
      expect { post_submission }.not_to change(Submission, :count)
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'requires a verified account' do
      log_in_as(create(:user, verified: false))
      expect { post_submission }.not_to change(Submission, :count)
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('verify your email address')
    end

    it 'blocks banned users' do
      create(:site_ban, user: artist)
      log_in_as(artist)
      expect { post_submission }.not_to change(Submission, :count)
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('You cannot take this action now.')
    end

    context 'when logged in' do
      before { log_in_as(artist) }

      it 'creates the submission, DAD + season entries and redirects to it' do
        expect { post_submission({}, { postfrequency: '3' }) }.to change(Submission, :count).by(1)

        sub = Submission.last
        expect(response).to redirect_to("/submissions/#{sub.id}")
        expect(sub.user_id).to eq(artist.id)
        expect(sub.title).to eq('My Piece')
        expect(sub.description).to eq('desc')
        expect(sub.time).to eq(30)
        expect(sub.nsfw_level).to eq(1)
        expect(sub.commentable).to be(true)
        expect(sub.allow_anon).to be(false)
        expect(sub.is_animated_gif).to be(false)
        expect(sub.num_comments).to eq(0)
        expect(sub.created_at).to eq(IntegrationHelpers::FROZEN_NOW)
        # approved is copied from the user (users.approved defaults to false)
        expect(sub.approved).to be(false)

        entries = ChallengeEntry.where(submission_id: sub.id).order(:challenge_id)
        expect(entries.map(&:challenge_id)).to eq([1, current_season.id])
        expect(entries.map(&:user_id).uniq).to eq([artist.id])
        expect(entries.map(&:created_at).uniq).to eq([IntegrationHelpers::FROZEN_NOW])

        expect(artist.reload.new_frequency).to eq(3)

        follow_redirect!
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('Unapproved')
        expect(page_text).to include('My Piece')
      end

      it 'copies approved=true from an approved user' do
        artist.update_retain_password(approved: true)
        post_submission
        expect(Submission.last.approved).to be(true)
      end

      it 'sets new_frequency to 0 when postfrequency is omitted' do
        artist.update_retain_password(new_frequency: 5)
        post_submission
        expect(artist.reload.new_frequency).to eq(0)
      end

      it 'stores the upload under submissions/<user name>/drawing/<id> with matching URLs' do
        post_submission
        sub = Submission.last

        expect(sub[:drawing]).to eq('lastan_1.png')
        expect(sub.drawing.url).to eq("/submissions/uploader/drawing/#{sub.id}/lastan_1.png")
        expect(sub.drawing.thumb.url).to eq("/submissions/uploader/drawing/#{sub.id}/thumb_lastan_1.png")
        expect(sub.drawing.avatar.url).to eq("/submissions/uploader/drawing/#{sub.id}/avatar_lastan_1.png")
        expect(sub.drawing.store_dir).to eq("submissions/uploader/drawing/#{sub.id}")
        expect(File.exist?(stored_path(sub))).to be(true)
        expect(File.exist?(stored_path(sub, 'thumb_lastan_1.png'))).to be(true)
        expect(File.exist?(stored_path(sub, 'avatar_lastan_1.png'))).to be(true)
        expect(File.binread(stored_path(sub)))
          .to eq(File.binread(Rails.root.join('app/assets/images/lastan_1.png')))
      end

      it 'uses the raw user name (including spaces) in the store dir' do
        spaced = create(:user, name: 'Two Words')
        log_in_as(spaced)
        post_submission
        sub = Submission.last
        expect(sub.drawing.store_dir).to eq("submissions/Two Words/drawing/#{sub.id}")
        expect(sub.drawing.url).to eq("/submissions/Two%20Words/drawing/#{sub.id}/lastan_1.png")
      end

      it 'accepts a gif upload (processing disabled, so not flagged animated)' do
        post_submission(drawing: fixture_upload('tiny.gif', 'image/gif'))
        sub = Submission.last
        expect(response).to redirect_to("/submissions/#{sub.id}")
        expect(sub.drawing.url).to eq("/submissions/uploader/drawing/#{sub.id}/tiny.gif")
        expect(sub.is_animated_gif).to be(false)
        expect(File.exist?(stored_path(sub, 'tiny.gif'))).to be(true)
      end

      it 'rejects a non-image extension' do
        # FIXED BUG (security): the extension allowlist was never consulted (protected method
        # with the old `whitelist` name), so any file was accepted and stored.
        expect { post_submission(drawing: fixture_upload('not_an_image.txt', 'text/plain')) }
          .not_to change(Submission, :count)
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('You are not allowed to upload "txt" files')
      end

      { 'tiny.webp' => 'image/webp', 'tiny.avif' => 'image/avif', 'tiny.jpg' => 'image/jpeg',
        'tiny.jfif' => 'image/jpeg' }.each do |name, mime|
        it "accepts #{name}" do
          post_submission(drawing: fixture_upload(name, mime))
          sub = Submission.last
          expect(response).to redirect_to("/submissions/#{sub.id}")
          expect(sub.drawing.url).to eq("/submissions/uploader/drawing/#{sub.id}/#{name}")
          expect(File.exist?(stored_path(sub, name))).to be(true)
        end
      end

      %w[html_disguised.png svg_disguised.png].each do |name|
        it "rejects #{name} (non-image content behind an image extension)" do
          expect { post_submission(drawing: fixture_upload(name, 'image/png')) }
            .not_to change(Submission, :count)
          expect(response).to have_http_status(:ok)
          expect(page_text).to include('You are not allowed to upload')
        end
      end

      it 're-renders the form when the drawing is missing' do
        expect { post_submission(drawing: nil) }.not_to change(Submission, :count)
        expect(response).to have_http_status(:ok)
        expect(page_text).to include("1 error prohibited this submission from being posted:")
        expect(page_text).to include("Drawing can't be blank")
        expect(ChallengeEntry.count).to eq(0)
      end

      it 'rejects a bad nsfw level' do
        post_submission(nsfw_level: '4')
        expect(page_text).to include('Nsfw level must be less than or equal to 3')
        post_submission(nsfw_level: '0')
        expect(page_text).to include('Nsfw level must be greater than or equal to 1')
        post_submission(nsfw_level: '')
        expect(page_text).to include("Nsfw level can't be blank")
        expect(page_text).to include('Nsfw level is not a number')
        expect(Submission.count).to eq(0)
      end

      it 'rejects a title over 100 characters and a description over 2000' do
        post_submission(title: 'x' * 101, description: 'y' * 2001)
        expect(Submission.count).to eq(0)
        expect(page_text).to include('Title is too long (maximum is 100 characters)')
        expect(page_text).to include('Description is too long (maximum is 2000 characters)')
      end

      it 'accepts a title of exactly 100 characters' do
        post_submission(title: 'x' * 100)
        expect(Submission.count).to eq(1)
      end

      it 'rejects zero, negative and fractional time' do
        post_submission(time: '0')
        expect(page_text).to include('Time must be greater than 0')
        post_submission(time: '-5')
        expect(page_text).to include('Time must be greater than 0')
        post_submission(time: '1.5')
        expect(page_text).to include('Time must be an integer')
        expect(Submission.count).to eq(0)
      end

      it 'allows a blank time' do
        post_submission(time: '')
        expect(Submission.last.time).to be_nil
      end

      it 'raises ParameterMissing without a submission param' do
        expect { post '/submissions', params: { postfrequency: '1' } }
          .to raise_error(ActionController::ParameterMissing)
      end

      it 'creates entries only for ticked active participations' do
        other = create(:challenge, name: 'Other', start_date: 2.days.ago.to_date)
        inactive = create(:challenge, name: 'Inactive', start_date: 2.days.ago.to_date)
        create(:participation, user: artist, challenge: custom, active: true)
        create(:participation, user: artist, challenge: other, active: true)
        create(:participation, user: artist, challenge: inactive, active: false)

        post_submission({}, { custom.id.to_s => '1', inactive.id.to_s => '1' })

        sub = Submission.last
        expect(ChallengeEntry.where(submission_id: sub.id).pluck(:challenge_id))
          .to contain_exactly(1, current_season.id, custom.id)
      end

      it 'does not duplicate the DAD/season entries when their participation checkboxes are sent' do
        create(:participation, user: artist, challenge: dad_challenge, active: true)
        create(:participation, user: artist, challenge: current_season, active: true)
        post_submission({}, { '1' => '1', current_season.id.to_s => '1' })
        sub = Submission.last
        expect(response).to redirect_to("/submissions/#{sub.id}")
        # the extra ChallengeEntry.create calls fail the uniqueness validation silently
        expect(ChallengeEntry.where(submission_id: sub.id).pluck(:challenge_id))
          .to contain_exactly(1, current_season.id)
      end

      it "adds time to this month's house participation only" do
        old_house = build(:house, house_start: Date.new(2022, 6, 1))
        old_house.save!(validate: false)
        old_hp = create(:house_participation, user: artist, house: old_house,
                                              join_date: Date.new(2022, 6, 1), score: 10)
        hp = create(:house_participation, user: artist, house: create(:house), score: 5)

        post_submission(time: '40')

        expect(hp.reload.score).to eq(45)
        expect(old_hp.reload.score).to eq(10)
      end

      it 'adds zero house points when time is blank' do
        hp = create(:house_participation, user: artist, house: create(:house), score: 5)
        post_submission(time: '')
        expect(hp.reload.score).to eq(5)
      end

      it 'does not enforce the daily submission limit server-side' do
        # Only the /submissions/new view checks User#can_make_submissions.
        create(:submission, user: artist)
        expect(artist.can_make_submissions.first).to be(false)
        expect { post_submission }.to change(Submission, :count).by(1)
        expect(response).to redirect_to("/submissions/#{Submission.last.id}")
      end

      it 'ignores a user_id param (always the current user)' do
        other = create(:user)
        post_submission(user_id: other.id.to_s)
        expect(Submission.last.user_id).to eq(artist.id)
      end

      context 'with JSON format' do
        it 'creates then crashes rendering the missing show.json template' do
          # PINNED BUG: format.json renders :show but there is no submissions/show.json template;
          # the submission and its entries are already committed when the error is raised.
          expect { post_submission({}, {}, '/submissions.json') }
            .to raise_error(ActionView::MissingTemplate)
          expect(Submission.count).to eq(1)
          expect(ChallengeEntry.count).to eq(2)
        end

        it 'returns 422 with the errors hash on validation failure' do
          post_submission({ drawing: nil, nsfw_level: '9' }, {}, '/submissions.json')
          expect(response).to have_http_status(:unprocessable_content)
          expect(JSON.parse(response.body)).to eq(
            'drawing' => ["can't be blank"],
            'nsfw_level' => ['must be less than or equal to 3']
          )
        end
      end
    end
  end

  describe 'GET /submissions/:id/edit' do
    let(:submission) { create(:submission, user: artist, title: 'Old', time: 30) }

    it 'requires login' do
      get "/submissions/#{submission.id}/edit"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'is owner only' do
      log_in_as(create(:user))
      get "/submissions/#{submission.id}/edit"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
    end

    it 'is forbidden to moderators who are not the owner' do
      log_in_as(moderator_user)
      get "/submissions/#{submission.id}/edit"
      expect(response).to have_http_status(:forbidden)
    end

    it 'blocks a banned owner' do
      create(:site_ban, user: artist)
      log_in_as(artist)
      get "/submissions/#{submission.id}/edit"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('You cannot take this action now.')
    end

    it 'shows the full form on the day of submission with participation checkboxes' do
      create(:participation, user: artist, challenge: custom, active: true)
      ChallengeEntry.create!(challenge: custom, submission: submission, user: artist)
      log_in_as(artist)
      get "/submissions/#{submission.id}/edit"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Time Spent (in minutes)')
      expect(page_text).to include('Ink Week')
      expect(response.body).to match(/name="#{custom.id}"[^>]*checked="checked"|checked="checked"[^>]*name="#{custom.id}"/)
    end

    it 'shows the limited form on a later day' do
      submission.update_column(:created_at, 1.day.ago)
      log_in_as(artist)
      get "/submissions/#{submission.id}/edit"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Because it is currently after the day of submission, your options for editing the submission are limited.')
      expect(page_text).not_to include('Time Spent (in minutes)')
    end
  end

  describe 'PATCH /submissions/:id' do
    let(:submission) do
      create(:submission, user: artist, title: 'Old', description: 'old desc', time: 30, commentable: true)
    end

    def patch_submission(sub, sub_params, extra = {}, path = nil)
      patch(path || "/submissions/#{sub.id}", params: { submission: sub_params }.merge(extra))
    end

    it 'requires login' do
      patch_submission(submission, title: 'New')
      expect(response).to have_http_status(:forbidden)
      expect(submission.reload.title).to eq('Old')
    end

    it 'is owner only' do
      log_in_as(create(:user))
      patch_submission(submission, title: 'New')
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
      expect(submission.reload.title).to eq('Old')
    end

    context 'as the owner' do
      before { log_in_as(artist) }

      it 'updates all fields on the same day and redirects' do
        patch_submission(submission, { title: 'New', description: 'new desc', nsfw_level: '2', time: '45',
                                       commentable: '0', allow_anon: '1' })
        expect(response).to redirect_to("/submissions/#{submission.id}")
        submission.reload
        expect([submission.title, submission.description, submission.nsfw_level, submission.time,
                submission.commentable, submission.allow_anon]).to eq(['New', 'new desc', 2, 45, false, true])
        expect(submission.approved).to be(true)
      end

      it 'leaves new_frequency alone without postfrequency and sets it when given' do
        artist.update_retain_password(new_frequency: 4)
        patch_submission(submission, title: 'A')
        expect(artist.reload.new_frequency).to eq(4)
        patch_submission(submission, { title: 'B' }, { postfrequency: '2' })
        expect(artist.reload.new_frequency).to eq(2)
      end

      it 'resets approval to the user approval when a new drawing is uploaded' do
        patch_submission(submission, drawing: fixture_upload('tiny.gif', 'image/gif'))
        submission.reload
        expect(submission.approved).to be(false)
        expect(submission.drawing.url).to eq("/submissions/uploader/drawing/#{submission.id}/tiny.gif")
        expect(File.exist?(stored_path(submission, 'tiny.gif'))).to be(true)
      end

      it 'keeps approval for an approved user uploading a new drawing' do
        artist.update_retain_password(approved: true)
        patch_submission(submission, drawing: png_upload)
        expect(submission.reload.approved).to be(true)
      end

      it 'adjusts house points when time changes' do
        hp = create(:house_participation, user: artist, house: create(:house), score: 100)
        patch_submission(submission, time: '50')
        expect(hp.reload.score).to eq(120)
      end

      it 'subtracts the old time even if it was blank (treated as 0)' do
        submission.update_column(:time, nil)
        hp = create(:house_participation, user: artist, house: create(:house), score: 100)
        patch_submission(submission, time: '15')
        expect(hp.reload.score).to eq(115)
      end

      it 'does not touch house points when time is not sent' do
        hp = create(:house_participation, user: artist, house: create(:house), score: 100)
        patch_submission(submission, title: 'x')
        expect(hp.reload.score).to eq(100)
      end

      it 'syncs custom challenge checkboxes, ignoring DAD and seasonal participations' do
        other = create(:challenge, name: 'Other', start_date: 2.days.ago.to_date)
        create(:participation, user: artist, challenge: custom, active: true)
        create(:participation, user: artist, challenge: other, active: true)
        create(:participation, user: artist, challenge: dad_challenge, active: true)
        create(:participation, user: artist, challenge: current_season, active: true)
        ChallengeEntry.create!(challenge_id: 1, submission: submission, user: artist)
        ChallengeEntry.create!(challenge: current_season, submission: submission, user: artist)
        ChallengeEntry.create!(challenge: other, submission: submission, user: artist)

        patch_submission(submission, { title: 'x' }, { custom.id.to_s => '1' })

        expect(ChallengeEntry.where(submission: submission).pluck(:challenge_id))
          .to contain_exactly(1, current_season.id, custom.id)

        patch_submission(submission, { title: 'y' }, { custom.id.to_s => '1' })
        expect(ChallengeEntry.where(submission: submission, challenge: custom).count).to eq(1)
      end

      it 're-renders edit with errors on validation failure' do
        patch_submission(submission, title: 'z' * 101)
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('Title is too long (maximum is 100 characters)')
        expect(submission.reload.title).to eq('Old')
      end

      it 'raises ParameterMissing without a submission param' do
        expect { patch "/submissions/#{submission.id}", params: { title: 'x' } }
          .to raise_error(ActionController::ParameterMissing)
      end

      context 'on a later day' do
        before { submission.update_column(:created_at, Time.utc(2022, 7, 14, 9)) }

        it 'only applies the limited params and leaves challenge entries alone' do
          create(:participation, user: artist, challenge: custom, active: true)
          hp = create(:house_participation, user: artist, house: create(:house), score: 100)

          patch_submission(submission, { title: 'Later', time: '99', drawing: fixture_upload('tiny.gif', 'image/gif'),
                                         nsfw_level: '3', commentable: '0' }, { custom.id.to_s => '1' })

          expect(response).to redirect_to("/submissions/#{submission.id}")
          submission.reload
          expect(submission.title).to eq('Later')
          expect(submission.nsfw_level).to eq(3)
          expect(submission.commentable).to be(false)
          expect(submission.time).to eq(30)
          expect(submission[:drawing]).to eq('lastan_1.png')
          expect(submission.approved).to be(true)
          expect(hp.reload.score).to eq(100)
          expect(ChallengeEntry.where(submission: submission).count).to eq(0)
        end

        it 'accepts a request with only non-limited params as a no-op update' do
          patch_submission(submission, time: '99')
          expect(response).to redirect_to("/submissions/#{submission.id}")
          expect(submission.reload.time).to eq(30)
        end
      end

      context 'with JSON format' do
        it 'updates then crashes on the missing show.json template' do
          # PINNED BUG: format.json renders :show but there is no submissions/show.json template.
          expect { patch_submission(submission, { title: 'Json' }, {}, "/submissions/#{submission.id}.json") }
            .to raise_error(ActionView::MissingTemplate)
          expect(submission.reload.title).to eq('Json')
        end

        it 'returns 422 with errors' do
          patch_submission(submission, { nsfw_level: '5' }, {}, "/submissions/#{submission.id}.json")
          expect(response).to have_http_status(:unprocessable_content)
          expect(JSON.parse(response.body)).to eq('nsfw_level' => ['must be less than or equal to 3'])
        end
      end
    end
  end

  describe 'DELETE /submissions/:id' do
    let(:submission) { create(:submission, user: artist, time: 30) }

    it 'requires login' do
      delete "/submissions/#{submission.id}"
      expect(response).to have_http_status(:forbidden)
      expect(Submission.exists?(submission.id)).to be(true)
    end

    it 'is owner only' do
      log_in_as(create(:user))
      delete "/submissions/#{submission.id}"
      expect(response).to have_http_status(:forbidden)
      expect(Submission.exists?(submission.id)).to be(true)
    end

    it 'blocks a banned owner' do
      create(:site_ban, user: artist)
      log_in_as(artist)
      delete "/submissions/#{submission.id}"
      expect(response).to have_http_status(:forbidden)
      expect(Submission.exists?(submission.id)).to be(true)
    end

    context 'as the owner' do
      before { log_in_as(artist) }

      it 'deletes on the same day, removing entries, house points and comment notifications' do
        hp = create(:house_participation, user: artist, house: create(:house), score: 100)
        ChallengeEntry.create!(challenge_id: 1, submission: submission, user: artist)
        comment = create(:comment, source: submission, user: create(:user))
        Notification.create!(user: artist, source: comment, body: 'hi')
        unrelated = Notification.create!(user: artist, source: create(:comment, source: create(:submission)), body: 'x')

        delete "/submissions/#{submission.id}"

        expect(response).to redirect_to('/submissions')
        expect(Submission.exists?(submission.id)).to be(false)
        expect(ChallengeEntry.where(submission_id: submission.id).count).to eq(0)
        expect(hp.reload.score).to eq(70)
        expect(Notification.where(source: comment).count).to eq(0)
        expect(Notification.exists?(unrelated.id)).to be(true)
        # comments are not destroyed and are left orphaned
        expect(Comment.exists?(comment.id)).to be(true)
      end

      it 'returns 204 for JSON' do
        delete "/submissions/#{submission.id}.json"
        expect(response).to have_http_status(:no_content)
        expect(Submission.exists?(submission.id)).to be(false)
      end

      it 'silently does nothing on a later day (204, no body)' do
        submission.update_column(:created_at, 1.day.ago)
        hp = create(:house_participation, user: artist, house: create(:house), score: 100)

        delete "/submissions/#{submission.id}"

        expect(response).to have_http_status(:no_content)
        expect(response.body).to be_empty
        expect(Submission.exists?(submission.id)).to be(true)
        expect(hp.reload.score).to eq(100)
      end
    end
  end
end
