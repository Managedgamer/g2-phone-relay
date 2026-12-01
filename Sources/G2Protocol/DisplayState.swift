// What the glasses are showing, worked out from the traffic in both directions,
// whoever sent it (the phone's own HUD or the PC through the relay). The phone
// uses it to send the right heartbeat every 5 s:
//   - Even's navigation screen up  -> navigation heartbeat (service 0x08, command 0);
//   - otherwise, an EvenHub page   -> page heartbeat (service 0xE0, command 12);
// and to pick "rebuild" rather than "create" when a page already exists.

import Foundation

struct DisplayState: Equatable {
    var pageExists = false
    var navActive = false

    /// A message about to be sent to the glasses.
    mutating func noteOutgoing(service: UInt8, payload: [UInt8]) {
        let command = Messages.header(payload).command ?? 0
        switch (service, command) {
        case (Service.evenHub, 9): pageExists = false  // shutdown page
        case (Service.navigation, 5): navActive = true  // start navigation
        case (Service.navigation, 12): navActive = false  // exit navigation
        default: break
        }
    }

    /// A complete message from the glasses.
    mutating func noteIncoming(_ frame: Frame) {
        let command = Messages.header(frame.payload).command ?? 0
        switch (frame.service, command) {
        case (Service.evenHub, 1):  // create-page reply
            pageExists = true
            navActive = false  // an EvenHub page replaces navigation
        case (Service.evenHub, 8):  // rebuild reply: 6 means done
            if Messages.replyCode(frame.payload) == 6 {
                pageExists = true
                navActive = false
            }
        case (Service.evenHub, 2):
            if let event = Messages.parseInputEvent(frame.payload),
                InputEvent.pageGone.contains(event.type)
            {
                pageExists = false
            }
        case (Service.navigation, 13):  // the glasses closed navigation
            navActive = false
        default:
            break
        }
    }
}
