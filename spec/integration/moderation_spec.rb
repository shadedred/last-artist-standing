# frozen_string_literal: true

# Characterization specs for user moderation (POST /users/:id/mod_action) and the
# global ApplicationController#ensure_unbanned gate. Time is frozen at
# 2022-07-15 12:00 UTC.
RSpec.describe 'User moderation' do
  let(:mod) { moderator_user(name: 'moddy') }
  let!(:victim) { create(:user, name: 'victim', approved: false) }

  def mod_action(user, **params)
    post "/users/#{user.id}/mod_action", params: params
  end

  def banned_page?
    response.status == 403 && page_text.include?('You cannot take this action now.')
  end

  describe 'access control' do
    it 'requires login' do
      mod_action(victim, approve: '', reason: 'x')
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
      expect(victim.reload.approved).to be(false)
    end

    it 'forbids normal users' do
      log_in_as(create(:user))
      mod_action(victim, approve: '', reason: 'x')
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
      expect(victim.reload.approved).to be(false)
      expect(ModeratorLog.count).to eq(0)
    end

    it 'forbids unverified moderators' do
      log_in_as(moderator_user(verified: false))
      mod_action(victim, approve: '', reason: 'x')
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to verify your email address')
    end

    it 'raises RecordNotFound for a missing user' do
      log_in_as(mod)
      expect { post '/users/999999/mod_action', params: { approve: '', reason: 'x' } }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  context 'as a moderator' do
    before { log_in_as(mod) }

    it 'requires a reason' do
      mod_action(victim, approve: '')
      expect(response).to redirect_to("/users/#{victim.id}")
      expect(flash[:danger]).to eq('You must specify a reason.')
      mod_action(victim, approve: '', reason: '')
      expect(flash[:danger]).to eq('You must specify a reason.')
      expect(victim.reload.approved).to be(false)
      expect(ModeratorLog.count).to eq(0)
    end

    it 'complains when no action is given' do
      mod_action(victim, reason: 'hmm')
      expect(response).to redirect_to("/users/#{victim.id}")
      expect(flash[:danger]).to eq('No action specified.')
    end

    it 'approves a user' do
      mod_action(victim, approve: '', reason: 'looks fine')
      expect(response).to redirect_to("/users/#{victim.id}")
      expect(victim.reload.approved).to be(true)
      log = ModeratorLog.last
      expect(log.attributes.slice('user_id', 'target_type', 'target_id', 'action', 'reason'))
        .to eq('user_id' => mod.id, 'target_type' => 'User', 'target_id' => victim.id,
               'action' => 'moddy has approved victim.', 'reason' => 'looks fine')
    end

    it 'bans a user, which blocks ensure_unbanned actions with the banned page' do
      mod_action(victim, ban: '8', reason: 'spamming')
      expect(response).to redirect_to("/users/#{victim.id}")
      ban = SiteBan.find_by!(user_id: victim.id)
      expect(ban.expiration).to eq(Date.new(2022, 7, 23))
      expect(ban.reason).to eq('spamming')
      expect(ModeratorLog.last.action).to eq('victim was banned for 8days by moddy')
      expect(ModeratorLog.last.reason).to eq('spamming')

      follow_redirect!
      expect(page_text).to include('Banned until Jul 23', 'Ban Reason: spamming', 'Ban History', 'Lift Ban')

      log_in_as(victim)
      get '/submissions/new'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('You cannot take this action now. Your ban will expire on Jul 23.')
      expect(page_text).to include('Reason: spamming')

      get "/users/#{victim.id}/edit"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Your ban will expire on Jul 23.')
    end

    it 'adjusts an existing ban rather than creating a new one' do
      mod_action(victim, ban: '8', reason: 'first')
      mod_action(victim, ban: '15', reason: 'second')
      expect(SiteBan.where(user_id: victim.id).count).to eq(1)
      ban = SiteBan.find_by!(user_id: victim.id)
      expect(ban.expiration).to eq(Date.new(2022, 7, 30))
      expect(ban.reason).to eq('second')
      expect(ModeratorLog.last.action).to eq("victim's ban was adjusted to 15days by moddy")
    end

    it 'a zero/garbage ban expires today, so it never takes effect' do
      mod_action(victim, ban: 'abc', reason: 'oops')
      ban = SiteBan.find_by!(user_id: victim.id)
      expect(ban.expiration).to eq(Date.new(2022, 7, 15))
      expect(ModeratorLog.last.action).to eq('victim was banned for 0days by moddy')
      log_in_as(victim)
      get '/submissions/new'
      expect(banned_page?).to be(false)
    end

    it 'lifts a ban by setting expiration to today' do
      mod_action(victim, ban: '8', reason: 'spam')
      mod_action(victim, lift_ban: '', reason: 'appealed')
      expect(response).to redirect_to("/users/#{victim.id}")
      expect(SiteBan.find_by!(user_id: victim.id).expiration).to eq(Date.new(2022, 7, 15))
      expect(ModeratorLog.last.action).to eq("moddy has lifted victim's ban (original expiry: 2022-07-23).")
      expect(ModeratorLog.last.reason).to eq('appealed')
      log_in_as(victim)
      get '/submissions/new'
      expect(response).to have_http_status(:ok)
    end

    it 'lifting when there is no ban does nothing' do
      mod_action(victim, lift_ban: '', reason: 'nothing')
      expect(response).to redirect_to("/users/#{victim.id}")
      expect(ModeratorLog.count).to eq(0)
      expect(SiteBan.count).to eq(0)
    end

    it 'marks for death: permanent ban, two logs, further ban changes ignored, destroy blocked' do
      mod_action(victim, mark_for_death: '', reason: 'evil')
      expect(response).to redirect_to("/users/#{victim.id}")
      victim.reload
      expect(victim.marked_for_death).to be(true)
      ban = SiteBan.find_by!(user_id: victim.id)
      expect(ban.expiration).to eq(Date.new(2022, 7, 15) + 99_999)
      expect(ban.reason).to eq('evil')
      expect(ModeratorLog.order(:id).pluck(:action)).to eq(['victim was banned for 99999days by moddy',
                                                             'MODDY HAS MARKED VICTIM FOR DEATH!'])

      follow_redirect!
      expect(page_text).to include('Marked For Death', 'Reason: evil')
      expect(page_text).not_to include('Lift Ban')

      mod_action(victim, lift_ban: '', reason: 'mercy')
      mod_action(victim, ban: '1', reason: 'shorter')
      expect(SiteBan.find_by!(user_id: victim.id).expiration).to eq(Date.new(2022, 7, 15) + 99_999)
      expect(ModeratorLog.count).to eq(2)

      # The user can still request deletion (users#destroy is not ban-gated) ...
      log_in_as(victim)
      delete "/users/#{victim.id}", params: { oldpassword: 'password' }
      expect(response).to redirect_to('http://www.example.com/')
      expect(victim.reload.marked_for_deletion).to be(true)
      # ... but the before_destroy hook aborts actual destruction.
      expect(victim.destroy).to be(false)
      expect(User.exists?(victim.id)).to be(true)
    end

    it 'hides a marked-for-death user from logged-out profile moderation UI' do
      mod_action(victim, mark_for_death: '', reason: 'evil')
      log_out
      get "/users/#{victim.id}"
      expect(response).to have_http_status(:ok)
      expect(page_text).not_to include('Marked For Death')
      expect(page_text).to include('Banned until Apr 28, 2296')
    end
  end

  describe 'ban expiry boundary (date column vs UTC timestamp string in raw SQL)' do
    let(:user) { create(:user) }

    before do
      SiteBan.create!(user: user, expiration: Date.new(2022, 7, 23), reason: 'boundary')
    end

    it 'is banned through the last second of the day before expiration' do
      travel_to(Time.utc(2022, 7, 22, 23, 59, 59))
      log_in_as(user)
      get '/submissions/new'
      expect(banned_page?).to be(true)
      expect(page_text).to include('Your ban will expire on Jul 23.')
    end

    it 'is unbanned from midnight UTC on the expiration date' do
      travel_to(Time.utc(2022, 7, 23, 0, 0, 0))
      log_in_as(user)
      get '/submissions/new'
      expect(response).to have_http_status(:ok)
      expect(banned_page?).to be(false)
    end

    it 'the profile banner follows the same boundary' do
      travel_to(Time.utc(2022, 7, 22, 23, 59, 59))
      get "/users/#{user.id}"
      expect(page_text).to include('Banned until Jul 23')
      travel_to(Time.utc(2022, 7, 23, 0, 0, 0))
      get "/users/#{user.id}"
      expect(page_text).not_to include('Banned until')
    end
  end
end
