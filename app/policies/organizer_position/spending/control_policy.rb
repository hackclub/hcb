# frozen_string_literal: true

OrganizerPosition::Spending::ControlPolicy = Authz::PunditFacade.for(Authz::OrganizerPosition::Spending::ControlPolicy)
