# frozen_string_literal: true

# Characterization specs for HousesController. Time is frozen at 2022-07-15 12:00 UTC,
# so the "current" houses are those with house_start 2022-07-01.
RSpec.describe 'Houses' do
  let(:month_start) { Date.new(2022, 7, 1) }

  def doc
    Nokogiri::HTML(response.body)
  end

  def house_cards
    doc.css('.house-card').map { |c| c.at_css('.card-header b').text.squish }
  end

  def make_houses(start = month_start, names = ['Red', 'Blue', 'Green'])
    # House validation forbids creating houses in past months, so skip validation.
    names.map do |n|
      house = House.new(house_name: n, house_start: start)
      house.save!(validate: false)
      house
    end
  end

  def add_member(house, user, score: 0, join_date: house.house_start)
    HouseParticipation.create!(house: house, user: user, score: score, join_date: join_date)
  end

  describe 'GET /houses' do
    it 'shows an empty-month message' do
      get '/houses'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('There are no houses for this month')
      expect(page_text).not_to include('(yet)')
      expect(page_text).to include('DAD Houses for:')
    end

    it 'says (yet) for a future month' do
      get '/houses', params: { date: { year: '2022', month: '8', day: '1' } }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('There are no houses for this month (yet)')
    end

    it 'lists the current month houses sorted by total score with totals and medals' do
      red, blue, green = make_houses
      a = create(:user, name: 'alice')
      b = create(:user, name: 'bob')
      c = create(:user, name: 'carol')
      add_member(red, a, score: 30)
      add_member(blue, b, score: 125)
      add_member(blue, c, score: 5)
      get '/houses'
      expect(response).to have_http_status(:ok)
      expect(house_cards).to eq(['Blue', 'Red', 'Green'])
      blue_card = doc.css('.house-card').find { |card| card.text.include?('Blue') }.text.squish
      expect(blue_card).to include('Total: 2 hr 10 min', 'User Avg: 1 hr 5 min', 'bob', '2 hr 5min', 'carol', '0 hr 5min')
      expect(blue_card).to include('🥇')
      expect(doc.css('.house-card').find { |card| card.text.include?('Red') }.text).to include('🥈')
      green_card = doc.css('.house-card').find { |card| card.text.include?('Green') }.text.squish
      expect(green_card).to include('🥉', 'Total: 0 hr 0 min', 'User Avg: 0 hr 0 min')
      # Logged out: no join or edit controls.
      expect(doc.css("form[action='/houses/#{red.id}/join']")).to be_empty
      expect(doc.css("a[href='/houses/#{red.id}/edit']")).to be_empty
    end

    it 'shows deleted users as Deleted User' do
      red, = make_houses
      u = create(:user)
      add_member(red, u, score: 10)
      HouseParticipation.where(user_id: u.id).update_all(user_id: nil)
      get '/houses'
      expect(page_text).to include('Deleted User')
    end

    it 'selects another month via the date[year]/date[month] hash' do
      make_houses(Date.new(2022, 6, 1), ['June House'])
      make_houses
      get '/houses', params: { date: { year: '2022', month: '6', day: '1' } }
      expect(response).to have_http_status(:ok)
      expect(house_cards).to eq(['June House'])
    end

    it 'crashes with year and month but no day' do
      # PINNED BUG: "2022-6" (values joined with '-') is not parseable by Date.parse.
      expect { get '/houses', params: { date: { year: '2022', month: '6' } } }.to raise_error(Date::Error)
    end

    it 'shows join and edit controls appropriately when logged in' do
      red, = make_houses
      user = create(:user)
      log_in_as(user)
      get '/houses'
      expect(doc.css("form[action='/houses/#{red.id}/join']")).not_to be_empty
      expect(doc.css("a[href='/houses/#{red.id}/edit']")).to be_empty

      add_member(red, user)
      get '/houses'
      expect(doc.css('form[action$="/join"]')).to be_empty
    end

    it 'shows edit links to moderators for current houses only' do
      red, = make_houses
      old, = make_houses(Date.new(2022, 6, 1), ['Old'])
      log_in_as(moderator_user)
      get '/houses'
      expect(doc.css("a[href='/houses/#{red.id}/edit']")).not_to be_empty
      get '/houses', params: { date: { year: '2022', month: '6', day: '1' } }
      expect(doc.css("a[href='/houses/#{old.id}/edit']")).to be_empty
      expect(doc.css("form[action='/houses/#{old.id}/join']")).to be_empty
    end

    it 'crashes on an invalid date' do
      # PINNED BUG: Date.parse of user-supplied params is not rescued.
      expect { get '/houses', params: { date: { year: '2022', month: '13', day: '1' } } }
        .to raise_error(Date::Error)
    end

    it 'crashes when date is a plain string (as linked from the moderation log)' do
      # PINNED BUG: the moderation page links to /houses?date=YYYY-MM-DD but index calls
      # params[:date].values, which does not exist on a String.
      expect { get '/houses', params: { date: '2022-07-01' } }.to raise_error(NoMethodError)
    end
  end

  describe 'unimplemented resource actions' do
    let!(:house) { make_houses.first }

    it 'GET /houses/:id is a 404' do
      as_production_errors { get "/houses/#{house.id}" }
      expect(response).to have_http_status(:not_found)
    end

    it 'GET /houses/new is a 404' do
      as_production_errors { get '/houses/new' }
      expect(response).to have_http_status(:not_found)
    end

    it 'POST /houses is a 404' do
      log_in_as(moderator_user)
      as_production_errors { post '/houses', params: { house: { house_name: 'X' } } }
      expect(response).to have_http_status(:not_found)
    end

    it 'DELETE /houses/:id is a 404' do
      log_in_as(moderator_user)
      as_production_errors { delete "/houses/#{house.id}" }
      expect(response).to have_http_status(:not_found)
      expect(House.exists?(house.id)).to be(true)
    end
  end

  describe 'GET /houses/:id/edit' do
    let!(:house) { make_houses.first }

    it 'is forbidden when logged out' do
      get "/houses/#{house.id}/edit"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
    end

    it 'is forbidden for normal users' do
      log_in_as(create(:user))
      get "/houses/#{house.id}/edit"
      expect(response).to have_http_status(:forbidden)
    end

    it 'renders the form for moderators' do
      log_in_as(moderator_user)
      get "/houses/#{house.id}/edit"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Create a new house', 'House Name:', 'Reason:')
      expect(doc.at_css('input[name="reason[reason]"]')).to be_present
      expect(doc.at_css('input[name="house[house_name]"]')['value']).to eq('Red')
    end

    it 'raises RecordNotFound for a missing house' do
      log_in_as(moderator_user)
      expect { get '/houses/999999/edit' }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe 'PATCH /houses/:id' do
    let!(:house) { make_houses.first }
    let(:mod) { moderator_user(name: 'themod') }

    it 'is forbidden for normal users' do
      log_in_as(create(:user))
      patch "/houses/#{house.id}", params: { house: { house_name: 'Hacked' }, reason: { reason: 'x' } }
      expect(response).to have_http_status(:forbidden)
      expect(house.reload.house_name).to eq('Red')
    end

    it 'renames the house and logs it when reason is given as reason[reason]' do
      log_in_as(mod)
      patch "/houses/#{house.id}", params: { house: { house_name: 'Crimson' }, reason: { reason: 'better name' } }
      expect(response).to redirect_to('/houses')
      expect(house.reload.house_name).to eq('Crimson')
      log = ModeratorLog.last
      expect(log.target).to eq(house)
      expect(log.user).to eq(mod)
      expect(log.action).to eq('themod has changed the name of Red to Crimson')
      expect(log.reason).to eq('better name')
    end

    it 're-renders the edit form when reason[reason] is blank' do
      log_in_as(mod)
      patch "/houses/#{house.id}", params: { house: { house_name: 'Crimson' }, reason: { reason: '' } }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('1 error prohibited this house from being created:')
      expect(page_text).to include('Must specify a reason.')
      expect(house.reload.house_name).to eq('Red')
      expect(ModeratorLog.count).to eq(0)
    end

    it 'crashes when reason is a plain string' do
      log_in_as(mod)
      # PINNED BUG: mod_params does params.require(:reason).permit(:reason); a scalar reason
      # makes require return a String which has no #permit.
      expect { patch "/houses/#{house.id}", params: { house: { house_name: 'Crimson' }, reason: 'because' } }
        .to raise_error(NoMethodError)
      expect(house.reload.house_name).to eq('Red')
    end

    it 'raises ParameterMissing when reason is absent' do
      log_in_as(mod)
      expect { patch "/houses/#{house.id}", params: { house: { house_name: 'Crimson' } } }
        .to raise_error(ActionController::ParameterMissing)
    end

    it 'logs and redirects even when the rename fails validation (duplicate name)' do
      log_in_as(mod)
      patch "/houses/#{house.id}", params: { house: { house_name: 'Blue' }, reason: { reason: 'dup' } }
      expect(response).to redirect_to('/houses')
      expect(house.reload.house_name).to eq('Red')
      expect(ModeratorLog.last.action).to eq('themod has changed the name of Red to Blue')
    end

    it 'logs and redirects even when the house is old' do
      old, = make_houses(Date.new(2022, 6, 1), ['Old'])
      log_in_as(mod)
      patch "/houses/#{old.id}", params: { house: { house_name: 'Renamed' }, reason: { reason: 'old' } }
      expect(response).to redirect_to('/houses')
      expect(old.reload.house_name).to eq('Old')
      expect(ModeratorLog.last.action).to eq('themod has changed the name of Old to Renamed')
    end
  end

  describe 'POST /houses/:id/join' do
    let!(:houses) { make_houses }
    let(:red) { houses[0] }
    let(:user) { create(:user) }

    it 'crashes when logged out' do
      # PINNED BUG: join only has ensure_unbanned, which dereferences current_user.id on nil.
      expect { post "/houses/#{red.id}/join" }.to raise_error(NoMethodError)
    end

    it 'joins and seeds the score from submissions in the last 10 days' do
      create(:submission, user: user, time: 100, created_at: Time.utc(2022, 7, 4, 23, 59))
      create(:submission, user: user, time: 30, created_at: Time.utc(2022, 7, 5, 0, 0))
      create(:submission, user: user, time: 15, created_at: Time.utc(2022, 7, 14))
      create(:submission, user: user, time: nil, created_at: Time.utc(2022, 7, 14))
      log_in_as(user)
      post "/houses/#{red.id}/join"
      expect(response).to redirect_to('/houses')
      expect(flash[:success]).to eq("You've joined Red!")
      hp = HouseParticipation.find_by!(user_id: user.id)
      expect(hp.house_id).to eq(red.id)
      expect(hp.score).to eq(45)
      expect(hp.join_date).to eq(Date.new(2022, 7, 15))
    end

    it 'counts from the house start when the house is under 10 days old' do
      travel_to(Time.utc(2022, 7, 8, 12)) # non-block form: the outer freeze is restored afterwards
      create(:submission, user: user, time: 100, created_at: Time.utc(2022, 6, 30, 23))
      create(:submission, user: user, time: 20, created_at: Time.utc(2022, 7, 1, 0, 0))
      log_in_as(user)
      post "/houses/#{red.id}/join"
      expect(HouseParticipation.find_by!(user_id: user.id).score).to eq(20)
    end

    it 'refuses when already in a house' do
      add_member(houses[1], user)
      log_in_as(user)
      post "/houses/#{red.id}/join"
      expect(response).to redirect_to('/houses')
      expect(flash[:error]).to eq('You cannot join this house because you are already in a house.')
      expect(HouseParticipation.where(user_id: user.id).count).to eq(1)
    end

    it 'treats membership in a previous month as not being in a house' do
      old, = make_houses(Date.new(2022, 6, 1), ['Old'])
      add_member(old, user, join_date: Date.new(2022, 6, 3))
      log_in_as(user)
      post "/houses/#{red.id}/join"
      expect(flash[:success]).to eq("You've joined Red!")
    end

    it 'refuses when the house is unbalanced (3+ more members than a rival)' do
      3.times { add_member(red, create(:user)) }
      log_in_as(user)
      post "/houses/#{red.id}/join"
      expect(flash[:error]).to eq('You cannot join this house because this house has too many members.' \
                                  ' Join a different house or wait for more people to join other houses.')
      expect(HouseParticipation.where(user_id: user.id)).to be_empty
    end

    it 'allows joining at a lead of 2' do
      2.times { add_member(red, create(:user)) }
      log_in_as(user)
      post "/houses/#{red.id}/join"
      expect(flash[:success]).to eq("You've joined Red!")
    end

    it 'refuses to join an old house' do
      old_houses = make_houses(Date.new(2022, 6, 1), ['Old A', 'Old B', 'Old C'])
      log_in_as(user)
      post "/houses/#{old_houses[0].id}/join"
      expect(flash[:error]).to eq('You cannot join this house because this is an old house.')
    end

    it 'crashes when the house has no rivals' do
      lonely, = make_houses(Date.new(2022, 5, 1), ['Lonely'])
      log_in_as(user)
      # PINNED BUG: House#unbalanced? calls rival(0).users with no nil check.
      expect { post "/houses/#{lonely.id}/join" }.to raise_error(NoMethodError)
    end

    it 'blocks banned users' do
      SiteBan.create!(user: user, expiration: Date.new(2022, 7, 20), reason: 'spam')
      log_in_as(user)
      post "/houses/#{red.id}/join"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('You cannot take this action now. Your ban will expire on Jul 20.')
      expect(page_text).to include('Reason: spam')
    end

    it 'raises RecordNotFound for a missing house' do
      log_in_as(user)
      expect { post '/houses/999999/join' }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end
