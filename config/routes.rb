# frozen_string_literal: true

OpenProject::Application.routes.draw do
  namespace :mattermost do
    resource :admin_settings, only: %i[show update], controller: "admin_settings" do
      post :test
      post :version
    end
  end

  resources :projects, only: [] do
    resource :mattermost_settings,
             controller: "mattermost/project_settings",
             only: %i[show update] do
      post :test
      post :test_dm
    end
  end
end
