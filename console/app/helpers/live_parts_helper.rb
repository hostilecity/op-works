# A part of a page that its worker can have fetched again (LivePart), from path, which has it too. A <turbo-frame> whose
# links are the page's.
module LivePartsHelper
  def live_part(id, path, &) = turbo_frame_tag(id, target: "_top", class: "block has-[>[hidden]]:hidden", data: { src: path }, &)
end
