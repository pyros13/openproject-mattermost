# frozen_string_literal: true

class MattermostInboundPost < ApplicationRecord
  belongs_to :work_package, optional: true
end
