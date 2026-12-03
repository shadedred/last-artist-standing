# frozen_string_literal: true

Rails.application.routes.draw do
  # Load balancer / container health check.
  get 'up' => 'rails/health#show', as: :rails_health_check

  root 'pages#home'

  # Static and top-level pages
  controller :pages do
    get :welcome, action: :home
    get :about
    get :help
    get :moderation
    get :news
  end
  get 'leaving_dad' => 'leaving_dad#index'

  # Sessions & signup
  controller :sessions do
    get :login, action: :new
    post :login, action: :create
    delete :logout, action: :destroy
  end
  get 'signup' => 'users#new'
  get 'find' => 'users#index'

  concern :moderatable do
    post :mod_action, on: :member
  end

  concern :commentable do
    resources :comments, only: %i[new create destroy], concerns: :moderatable
  end

  # Forums
  resources :boards, param: :alias, path: 'forums', only: %i[index show]
  resources :discussions, path: 'forums/threads', only: %i[show new create destroy],
                          concerns: %i[commentable moderatable]

  resources :challenges, concerns: :moderatable do
    get :entries, on: :member
  end

  resources :submissions, concerns: %i[commentable moderatable]

  resources :users, concerns: :moderatable do
    member do
      get :submissions
      get :delete
    end
    post :cancel_delete, as: :cancel_delete
  end

  scope 'users/:user_id', controller: :email_verifications do
    get 'email_verification', action: :new, as: :new_email_verification
    post 'email_verification', action: :create, as: :email_verifications
    get 'email_verification/:token', action: :edit, as: :edit_email_verification
    post 'email_verification/:token', action: :update, as: :email_verification
  end

  controller :followers do
    post 'follow/:id', action: :follow, as: :follow
    post 'unfollow/:id', action: :unfollow, as: :unfollow
  end

  resources :houses, only: %i[index edit update] do
    post :join, on: :member
  end

  resources :moderator_applications

  resources :notifications, only: :index do
    post :mark_as_read, on: :collection
  end

  resources :password_resets, only: %i[new create edit update]

  # Cross-site authentication (only when configured).
  if ENV['X_AUTH_HOST'].present?
    scope 'x_site_auth', controller: :x_site_auth, as: :x_site_auth do
      get :auto_login_available
      get :login
      post :sign
    end
  end
end
