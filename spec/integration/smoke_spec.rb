# frozen_string_literal: true

RSpec.describe 'Integration harness' do
  it 'seeds DAD as challenge 1 and freezes time' do
    expect(Challenge.find(1).name).to eq('Do Art Daily')
    expect(Challenge.current_season.name).to eq('Summer Challenge 2022')
    expect(Time.now.utc.to_date).to eq(Date.new(2022, 7, 15))
    expect(PatchNote.count).to be > 0
  end

  it 'logs in through the real endpoint' do
    user = create(:user)
    log_in_as(user)
    expect(session[:user_id]).to eq(user.id)
    get '/'
    expect(response).to have_http_status(:ok)
  end
end
