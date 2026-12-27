# A part of an open page that changed on the worker (LOCAL-TIME). A partial that the worker renders has nobody's time zone, so
# it only says which part it is, and the page fetches it (LivePartsHelper#live_part, app/javascript/application.js).
module LivePart
  # record and name are the stream's, as turbo_stream_from has them. ids: live_part's.
  def self.reload(record, name, *ids)
    ids.each { Turbo::StreamsChannel.broadcast_action_to(record, name, action: :reload_part, target: _1, render: false) }
  end
end
