//
// Copyright 2020 Adobe. All rights reserved.
// This file is licensed to you under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License. You may obtain a copy
// of the License at http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software distributed under
// the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR REPRESENTATIONS
// OF ANY KIND, either express or implied. See the License for the specific language
// governing permissions and limitations under the License.
//

import AEPCore
import AEPServices
import Foundation

/// This class is used to process the Experience Edge network responses when the ResponseCallback is invoked with a response or error message. The response processing
/// consists in parsing the server response message and dispatching response content and/or error response content events and storing the response payload (if needed).
/// - See also: `EdgeResponse` and  `NetworkResponseCallback`
class NetworkResponseHandler {
    private let LOG_TAG = "NetworkResponseHandler"
    private let serialQueue = DispatchQueue(label: "com.adobe.edge.eventsDictionary") // serial queue for atomic operations
    private let dataStore = NamedCollectionDataStore(name: EdgeConstants.EXTENSION_NAME)
    private var updateLocationHint: (String, _ ttlSeconds: TimeInterval) -> Void

    /// Behaviour switch for early per-event completion (index-advance), mirroring
    /// `aepsdk-edge-android`'s `NetworkResponseHandler.earlyPerEventCompletionEnabled`. When `true`
    /// (default), a batched event's completion fires as soon as a response fragment for a higher
    /// `eventIndex` is observed (all lower-index events are then known complete), instead of waiting
    /// for the whole batch's stream to close. The highest index and anything still pending complete
    /// at stream close (`processResponseOnComplete`), exactly as before. Only relevant to multi-event
    /// batched responses; single events, consent, batch-of-1 are unaffected either way.
    nonisolated(unsafe) static var earlyPerEventCompletionEnabled = true

    // the order of the request events matter for matching them with the response events
    private var sentEventsWaitingResponse = ThreadSafeDictionary<String, [Event]>()

    // early-completion progress, keyed by requestId: highest eventIndex observed in the response so far
    private var highestObservedIndex = ThreadSafeDictionary<String, Int>()
    // early-completion progress, keyed by requestId: number of leading events already completed
    // (monotonic; guarantees each event completes exactly once)
    private var nextCompletionIndex = ThreadSafeDictionary<String, Int>()

    /// Date of the last generic identity reset request event, for more info see `shouldIgnoreStorePayload`
    private var lastResetDate = Atomic<Date>(Date(timeIntervalSince1970: 0))

    init(updateLocationHint: @escaping (_ hint: String, _ ttlSeconds: TimeInterval) -> Void) {
        self.updateLocationHint = updateLocationHint
        lastResetDate = Atomic<Date>(loadResetDateFromPersistence() ?? Date(timeIntervalSince1970: 0))
    }

    /// Adds the requestId in the internal `sentEventsWaitingResponse` with the associated list of events.
    /// This list should maintain the order of the received events for matching with the response event index.
    /// If the same requestId was stored before, the new list will replace the existing events.
    /// - Parameters:
    ///   - requestId: batch request id
    ///   - batchedEvents: batched events sent to ExEdge
    func addWaitingEvents(requestId: String, batchedEvents: [Event]) {
        guard !requestId.isEmpty, !batchedEvents.isEmpty else { return }

        serialQueue.sync {
            if self.sentEventsWaitingResponse[requestId] != nil {
                Log.warning(label: self.LOG_TAG, "Name collision for requestId \(requestId), events list is overwritten.")
            }

            self.sentEventsWaitingResponse[requestId] = batchedEvents
        }
    }

    /// Adds the requestId in the internal `sentEventsWaitingResponse` with the associated event.
    /// If the same requestId was stored before, the new list will replace the existing event(s).
    /// - Parameters:
    ///   - requestId: batch request id
    ///   - event: the event sent to ExEdge
    func addWaitingEvent(requestId: String, event: Event) {
        addWaitingEvents(requestId: requestId, batchedEvents: [event])
    }

    /// Remove the requestId in the internal `sentEventsWaitingResponse` along with the associated list of events.
    /// - Parameter requestId: batch request id
    /// - Returns: the list of unique `Event`s associated with the `requestId` that were removed
    func removeWaitingEvents(requestId: String) -> [Event]? {
        guard !requestId.isEmpty else { return nil }

        _ = highestObservedIndex.removeValue(forKey: requestId)
        _ = nextCompletionIndex.removeValue(forKey: requestId)
        return sentEventsWaitingResponse.removeValue(forKey: requestId)
    }

    /// Returns the list of unique event ids associated with the provided requestId or empty if not found.
    /// - Parameter requestId: batch request id
    /// - Returns: the list of events associated with the requestId or nil if none found
    func getWaitingEvents(requestId: String) -> [Event]? {
        guard !requestId.isEmpty else { return nil }
        return sentEventsWaitingResponse[requestId]
    }

    /// Sets the last reset date
    /// - Parameter date: a `Date`
    func setLastReset(date: Date) {
        lastResetDate.mutate {$0 = date}
        dataStore.set(key: EdgeConstants.DataStoreKeys.RESET_IDENTITIES_DATE, value: date.timeIntervalSince1970)
    }

    /// Decodes the response as `EdgeResponse` and handles the event handles, errors and warnings received from the server
    /// - Parameters:
    ///   - jsonResponse: JSON formatted response received from the server
    ///   - requestId: request id associated with current response
    func processResponseOnSuccess(jsonResponse: String, requestId: String) {
        guard let data = jsonResponse.data(using: .utf8) else { return }
        // Multiple events cannot be batched if there was a reset in between them
        let ignoreStorePayloads = shouldIgnoreStorePayload(requestId: requestId)

        if let edgeResponse = try? JSONDecoder().decode(EdgeResponse.self, from: data) {
            Log.debug(label: LOG_TAG,
                      "processResponseOnSuccess - Received server response:\n \(jsonResponse), request id \(requestId)")

            // Handle the event handles, errors and warnings coming from server in a single merged pass,
            // processed in ascending eventIndex order so that, for each index, that index's handle +
            // error + warning are all recorded before the completion boundary advances past it. This
            // guarantees an event that has both a handle and an error receives both its `onComplete` and
            // its `onError`, and that a lower-index error is never dropped by a higher-index handle
            // completing its event early.
            processResponseItems(edgeResponse: edgeResponse,
                                 requestId: requestId,
                                 ignoreStorePayloads: ignoreStorePayloads)
        } else {
            Log.warning(label: LOG_TAG,
                        "processResponseOnSuccess - The conversion to JSON failed for server response: \(jsonResponse), request id \(requestId)")
        }
    }

    /// Decodes the response as `EdgeResponse` and extracts the errors if possible, otherwise decodes it as `EdgeResponseError` and dispatches error events for the errors/warnings
    /// received from the server.
    /// - Parameters:
    ///   - jsonError: JSON formatted error response received from the server
    ///   - requestId: request id associated with current response
    func processResponseOnError(jsonError: String, requestId: String) {
        guard let data = jsonError.data(using: .utf8) else { return }
        Log.debug(label: LOG_TAG, "processResponseOnError - Processing server error response:\n \(jsonError), request id \(requestId)")

        if let edgeResponse = try? JSONDecoder().decode(EdgeResponse.self, from: data), edgeResponse.errors != nil {
            // this is an error coming from Konductor, read the error from the errors node
            dispatchEventErrors(errorsArray: edgeResponse.errors, requestId: requestId)
        } else if let edgeErrorResponse = try? JSONDecoder().decode(EdgeResponseError.self, from: data) {
            // generic server error, return the error as is
            dispatchEventErrors(errorsArray: [edgeErrorResponse], requestId: requestId)
        } else {
            Log.warning(label: LOG_TAG,
                        "processResponseOnError - The conversion to JSON failed for generic error response: \(jsonError), " +
                            "request id \(requestId)")
        }
    }

    /// Processes the "on complete" response from the network layer by:
    /// 1. Unregistering request callbacks for each event and
    /// 2. Dispatching completion events for events that have specifically requested one.
    ///
    /// Events already completed early (see `sweepCompletions`) are not completed again here — only
    /// the highest-indexed event and anything still pending complete at stream close.
    /// - Parameter requestId: The network request ID used to fetch the associated request events.
    func processResponseOnComplete(requestId: String) {
        // Capture progress BEFORE removeWaitingEvents clears it.
        let alreadyCompleted = NetworkResponseHandler.earlyPerEventCompletionEnabled ? completedCountFor(requestId: requestId) : 0

        guard let removedWaitingEvents = removeWaitingEvents(requestId: requestId) else { return }

        guard alreadyCompleted < removedWaitingEvents.count else { return }

        for index in alreadyCompleted..<removedWaitingEvents.count {
            completeEvent(requestId: requestId, event: removedWaitingEvents[index])
        }
    }

    /// - Returns: the number of leading events already early-completed for `requestId` (0 if none).
    private func completedCountFor(requestId: String) -> Int {
        return serialQueue.sync {
            self.nextCompletionIndex[requestId] ?? 0
        }
    }

    /// Completes a single waiting `event`: unregisters its completion handler and, if the event
    /// requested it via `request.sendCompletion`, dispatches its `CONTENT_COMPLETE` response event.
    /// This is the per-event completion action, called either early (index-advance) or at stream close.
    private func completeEvent(requestId: String, event: Event) {
        CompletionHandlersManager.shared.unregisterCompletionHandler(forRequestEventId: event.id.uuidString)

        if sendCompletionRequested(event: event) {
            let eventData = addEventAndRequestIdToDictionary([:], requestId: requestId, requestEventId: nil)

            let responseEvent = event.createResponseEvent(
                name: EdgeConstants.EventName.CONTENT_COMPLETE,
                type: EventType.edge,
                source: EventSource.contentComplete,
                data: eventData
            )
            MobileCore.dispatch(event: responseEvent)
        }
    }

    /// Records the highest indexed `eventIndex` observed so far for `requestId`, used to drive early
    /// per-event completion. No-op when early completion is disabled or `index` is nil (global handles
    /// / no-index broadcast errors — those must never advance completion).
    ///
    /// If an index arrives that is lower than the completion boundary already reached, that violates
    /// the assumed grouping (data for an event that was already completed); it is logged at WARNING for
    /// investigation and otherwise ignored (the boundary is never moved backwards, so no event is
    /// completed twice).
    private func recordObservedIndex(requestId: String, index: Int?) {
        guard NetworkResponseHandler.earlyPerEventCompletionEnabled, let index = index, index >= 0 else { return }

        serialQueue.sync {
            if let completed = self.nextCompletionIndex[requestId], index < completed {
                Log.warning(label: self.LOG_TAG,
                            "Unexpected response ordering: eventIndex \(index) arrived for request id (\(requestId)) " +
                            "after events through index \(completed - 1) were already completed. Not re-completing; " +
                            "investigate response grouping/ordering.")
                return
            }

            let current = self.highestObservedIndex[requestId] ?? -1
            if index > current {
                self.highestObservedIndex[requestId] = index
            }
        }
    }

    /// - Returns: the highest indexed `eventIndex` observed so far for `requestId`, or -1 if none observed.
    private func highestObservedIndexFor(requestId: String) -> Int {
        return serialQueue.sync {
            self.highestObservedIndex[requestId] ?? -1
        }
    }

    /// Completes every waiting event for `requestId` whose position is at or after the current
    /// completion boundary and strictly below `exclusiveUpperBound`, advancing the boundary so each
    /// event completes exactly once.
    /// - Parameters:
    ///   - requestId: the batch request id
    ///   - exclusiveUpperBound: complete events with index in `[nextCompletionIndex, min(exclusiveUpperBound, count))`
    private func sweepCompletions(requestId: String, exclusiveUpperBound: Int) {
        var toComplete: [Event] = []
        serialQueue.sync {
            guard let events = self.sentEventsWaitingResponse[requestId] else { return }
            var next = self.nextCompletionIndex[requestId] ?? 0
            let limit = min(exclusiveUpperBound, events.count)
            while next < limit {
                toComplete.append(events[next])
                next += 1
            }
            self.nextCompletionIndex[requestId] = next
        }

        for event in toComplete {
            completeEvent(requestId: requestId, event: event)
        }
    }

    /// Determines whether a completion event has been requested based on the boolean value of `request.sendCompletion` in the provided `event`.
    /// - Parameter event: The `Event` whose data is checked for a completion event request.
    /// - Returns: `true` if the `event` is requesting a completion event; `false` otherwise.
    func sendCompletionRequested(event: Event) -> Bool {
        return (event.data?[EdgeConstants.EventDataKeys.Request.KEY] as? [String: Any])?[EdgeConstants.EventDataKeys.Request.SEND_COMPLETION] as? Bool ?? false
    }

    /// One item from a success response, tagged with the `eventIndex` it applies to. Used to merge the
    /// handle / error / warning channels into a single ascending-index processing order.
    private enum ResponseItem {
        case handle(EdgeEventHandle, index: Int)
        case error(EdgeResponseError, index: Int)
        case warning(EdgeEventWarning, index: Int)

        var index: Int {
            switch self {
            case let .handle(_, index), let .error(_, index), let .warning(_, index):
                return index
            }
        }
    }

    /// Processes a decoded success response's handles, errors and warnings in a single merged pass,
    /// ordered by ascending `eventIndex`, so that for each index that index's handle + error + warning
    /// are all recorded before the completion boundary advances past it.
    ///
    /// Ordering:
    /// 1. No-`eventIndex` handles first (global side effects such as `state:store` / `locationHint:result`,
    ///    applied up front; they never advance completion).
    /// 2. All indexed items (handles + errors + warnings), sorted ascending by `eventIndex` — stable so
    ///    that within one index the order is handle -> error -> warning. For each, complete all
    ///    lower-index events (whose data is now fully recorded) before recording/dispatching this item.
    /// 3. No-`eventIndex` broadcast errors/warnings last (they apply to the whole request and must not
    ///    advance completion).
    /// 4. The early per-event completion boundary is advanced to just below the highest index observed;
    ///    the highest index and anything still pending complete at stream close (`processResponseOnComplete`).
    /// - Parameters:
    ///   - edgeResponse: the decoded `EdgeResponse`
    ///   - requestId: the request identifier, used for logging and to identify the request events
    ///   - ignoreStorePayloads: if true, the store payloads for this response will not be processed
    private func processResponseItems(edgeResponse: EdgeResponse, requestId: String, ignoreStorePayloads: Bool) {
        // 1) No-index handles first — apply side effects and dispatch up front.
        for handle in (edgeResponse.handle ?? []) where handle.eventIndex == nil {
            processSingleHandle(handle, requestId: requestId, ignoreStorePayloads: ignoreStorePayloads)
        }

        // 2) All indexed items, ascending by eventIndex (stable: handle -> error -> warning per index).
        // For each, complete lower-index events (their data is now fully recorded) before this item.
        for item in indexedResponseItems(from: edgeResponse).sorted(by: { $0.index < $1.index }) {
            recordObservedIndex(requestId: requestId, index: item.index)
            if NetworkResponseHandler.earlyPerEventCompletionEnabled {
                sweepCompletions(requestId: requestId, exclusiveUpperBound: item.index)
            }
            processResponseItem(item, requestId: requestId, ignoreStorePayloads: ignoreStorePayloads)
        }

        // 3) No-index broadcast errors/warnings last — whole-request, do not advance completion.
        for error in (edgeResponse.errors ?? []) where error.report?.eventIndex == nil {
            processError(error, requestId: requestId)
        }
        for warning in (edgeResponse.warnings ?? []) where warning.report?.eventIndex == nil {
            processWarning(warning, requestId: requestId)
        }

        // 4) Early per-event completion: complete every waiting event strictly below the highest index
        // observed so far. The highest index (and anything still pending) completes at stream close.
        if NetworkResponseHandler.earlyPerEventCompletionEnabled {
            sweepCompletions(requestId: requestId, exclusiveUpperBound: highestObservedIndexFor(requestId: requestId))
        }
    }

    /// Collects every handle/error/warning that carries an `eventIndex` into a single list, tagged by
    /// index, preserving channel order (handles, then errors, then warnings) so a stable sort yields
    /// handle -> error -> warning within one index.
    private func indexedResponseItems(from edgeResponse: EdgeResponse) -> [ResponseItem] {
        var items: [ResponseItem] = []
        for handle in (edgeResponse.handle ?? []) {
            if let index = handle.eventIndex { items.append(.handle(handle, index: index)) }
        }
        for error in (edgeResponse.errors ?? []) {
            if let index = error.report?.eventIndex { items.append(.error(error, index: index)) }
        }
        for warning in (edgeResponse.warnings ?? []) {
            if let index = warning.report?.eventIndex { items.append(.warning(warning, index: index)) }
        }
        return items
    }

    /// Records and dispatches a single indexed `ResponseItem` via its channel-specific processor.
    private func processResponseItem(_ item: ResponseItem, requestId: String, ignoreStorePayloads: Bool) {
        switch item {
        case let .handle(handle, _):
            processSingleHandle(handle, requestId: requestId, ignoreStorePayloads: ignoreStorePayloads)
        case let .error(error, _):
            processError(error, requestId: requestId)
        case let .warning(warning, _):
            processWarning(warning, requestId: requestId)
        }
    }

    /// Processes a single event handle: applies its store/location-hint side effect, dispatches it as a
    /// response event and notifies the completion handler. Does NOT advance the completion boundary —
    /// the caller (`processResponseItems`) owns index tracking and sweeping.
    /// - See also: handleStoreEventHandle(handle: EdgeEventHandle)
    private func processSingleHandle(_ eventHandle: EdgeEventHandle, requestId: String, ignoreStorePayloads: Bool) {
        let requestEvent = resolveHandleRequestEvent(eventIndex: eventHandle.eventIndex, handleType: eventHandle.type, requestId: requestId)
        if ignoreStorePayloads {
            Log.debug(label: LOG_TAG, "Identities were reset recently, ignoring state:store payload for request with id: \(requestId)")
        } else {
            if let type = eventHandle.type {
                if EdgeConstants.JsonKeys.Response.EventHandleType.STORE == type {
                    handleStoreEventHandle(handle: eventHandle)
                } else if EdgeConstants.JsonKeys.Response.EventHandleType.LOCATION_HINT == type {
                    handleLocationHintHandle(handle: eventHandle)
                }
            }
        }

        guard let eventHandleAsDictionary = eventHandle.asDictionary() else { return }
        dispatchResponseEvent(handleAsDictionary: eventHandleAsDictionary,
                              requestId: requestId,
                              parentRequestEvent: requestEvent,
                              eventSource: eventHandle.type)
        CompletionHandlersManager.shared.eventHandleReceived(forRequestEventId: requestEvent?.id.uuidString, eventHandle)
    }

    /// Records and dispatches a single error: logs it, resolves the target event(s) (a specific event
    /// when it carries an `eventIndex`, or a fan-out to every waiting event when it does not) and
    /// notifies each event's completion handler via `eventErrorReceived` so `onError` fires. Does NOT
    /// advance the completion boundary — the caller owns index tracking and sweeping.
    private func processError(_ error: EdgeResponseError, requestId: String) {
        guard let errorAsDictionary = error.asDictionary() else { return }
        logErrorMessage(errorAsDictionary, isError: true, requestId: requestId)

        let eventIndex = error.report?.eventIndex
        let publicEdgeEventError = error.asPublicEdgeEventError()

        // A root-level (no-index) error on a batch of N>1 events is fanned out to every waiting event,
        // since any of them could be the one that actually failed.
        for requestEvent in resolveErrorRequestEvents(eventIndex: eventIndex, requestId: requestId) {
            let eventData = addEventAndRequestIdToDictionary(errorAsDictionary,
                                                             requestId: requestId,
                                                             requestEventId: requestEvent?.id.uuidString)
            guard !eventData.isEmpty else { continue }
            dispatchResponseEventWithData(eventData, parentRequestEvent: requestEvent, isErrorResponseEvent: true, eventSource: nil)
            CompletionHandlersManager.shared.eventErrorReceived(forRequestEventId: requestEvent?.id.uuidString, publicEdgeEventError)
        }
    }

    /// Records and dispatches a single warning: logs it and resolves the target event(s) (a specific
    /// event when it carries an `eventIndex`, or a fan-out to every waiting event when it does not).
    /// Unlike an error, a warning does not fire `onError`. Does NOT advance the completion boundary.
    private func processWarning(_ warning: EdgeEventWarning, requestId: String) {
        guard let warningsAsDictionary = warning.asDictionary() else { return }
        logErrorMessage(warningsAsDictionary, isError: false, requestId: requestId)

        let eventIndex = warning.report?.eventIndex

        // A root-level (no-index) warning on a batch of N>1 events is fanned out to every waiting event,
        // since any of them could be the one it actually applies to.
        for requestEvent in resolveErrorRequestEvents(eventIndex: eventIndex, requestId: requestId) {
            let eventData = addEventAndRequestIdToDictionary(warningsAsDictionary,
                                                             requestId: requestId,
                                                             requestEventId: requestEvent?.id.uuidString)
            guard !eventData.isEmpty else { continue }
            dispatchResponseEventWithData(eventData, parentRequestEvent: requestEvent, isErrorResponseEvent: true, eventSource: nil)
        }
    }

    /// Extracts the request event paired with this event handle/error handle based on the index. If no match is found, this method returns nil.
    ///
    /// - Parameters:
    ///   - forEventIndex: the `EdgeEventHandle`/ `EdgeResponseError` event index
    ///   - requestId: edge request id used to fetch the waiting events associated with it (if any)
    /// - Returns: the request event for which this event handle was received, nil if not found
    private func extractRequestEvent(forEventIndex eventIndex: Int, requestId: String) -> Event? {
        guard let requestEventList = getWaitingEvents(requestId: requestId) else { return nil }
        guard eventIndex >= 0, eventIndex < requestEventList.count else { return nil }
        return requestEventList[eventIndex]
    }

    /// Determines whether `handleType` is a session/batch-scoped handle type that carries no `eventIndex`
    /// by design (`state:store`, `locationHint:result`) — these apply to the whole request rather than a
    /// specific event, so they are broadcast rather than attributed to one event.
    private func isGlobalHandleType(_ handleType: String?) -> Bool {
        guard let handleType = handleType else { return false }
        return handleType == EdgeConstants.JsonKeys.Response.EventHandleType.STORE
            || handleType == EdgeConstants.JsonKeys.Response.EventHandleType.LOCATION_HINT
    }

    /// Resolves the request event a handle should be attributed to. Mirrors `aepsdk-edge-android`'s
    /// routing policy for the handle channel — needed because batching means a response can now have
    /// more than one waiting event, so a missing `eventIndex` is no longer unambiguous:
    /// - `eventIndex` present -> the specific event at that position (`extractRequestEvent`).
    /// - `eventIndex` absent, exactly one waiting event -> unambiguous; route to it (ExEdge omits
    ///   `eventIndex` when the request has a single event).
    /// - `eventIndex` absent, multiple waiting events, a global handle type (`state:store`,
    ///   `locationHint:result`) -> broadcast: nil parent. The side effect (store payload / location hint
    ///   update) is still applied globally regardless of attribution.
    /// - `eventIndex` absent, multiple waiting events, any other handle type -> unexpected; nil parent,
    ///   logged as a warning so it can be investigated.
    private func resolveHandleRequestEvent(eventIndex: Int?, handleType: String?, requestId: String) -> Event? {
        if let eventIndex = eventIndex {
            return extractRequestEvent(forEventIndex: eventIndex, requestId: requestId)
        }

        guard let waitingEvents = getWaitingEvents(requestId: requestId), !waitingEvents.isEmpty else { return nil }
        if waitingEvents.count == 1 {
            return waitingEvents.first ?? nil
        }

        if isGlobalHandleType(handleType) {
            Log.trace(label: LOG_TAG, "Handle type '\(handleType ?? "unknown")' is a global handle (no eventIndex) - broadcasting with nil parent (requestId: \(requestId))")
        } else {
            Log.warning(label: LOG_TAG,
                        "Handle type '\(handleType ?? "unknown")' has no eventIndex in a batch of \(waitingEvents.count) events " +
                        "and is not a known global type - skipping per-event attribution (requestId: \(requestId))")
        }
        return nil
    }

    /// Resolves the request event(s) an error/warning should be attributed to. Mirrors
    /// `aepsdk-edge-android`'s routing policy for the error/warning channel:
    /// - `eventIndex` present -> a single-element result routed via `extractRequestEvent`.
    /// - `eventIndex` absent, no waiting events registered -> a single `nil` (broadcast), preserving
    ///   behavior for callers that never registered waiting events.
    /// - `eventIndex` absent, one or more waiting events -> fan out: one dispatch per waiting event. A
    ///   single waiting event naturally yields that one event (pre-batching contract unchanged); a
    ///   root-level error/warning on a batch of N>1 is delivered to every event, since any of them could
    ///   be the one it actually applies to.
    private func resolveErrorRequestEvents(eventIndex: Int?, requestId: String) -> [Event?] {
        if let eventIndex = eventIndex {
            return [extractRequestEvent(forEventIndex: eventIndex, requestId: requestId)]
        }

        guard let waitingEvents = getWaitingEvents(requestId: requestId), !waitingEvents.isEmpty else {
            return [nil]
        }

        return waitingEvents
    }

    /// Dispatches a response event with the provided event handle as `[String: Any]`, including the request event id and request identifier
    /// - Parameters:
    ///   - handleAsDictionary: represents an `EdgeEventHandle` parsed as [String:Any]
    ///   - requestId: the edge request identifier associated with this response
    ///   - parentRequestEvent: the parent request event for which this response event handle was received
    ///   - eventSource type of the `EdgeEventHandle`
    private func dispatchResponseEvent(handleAsDictionary: [String: Any], requestId: String, parentRequestEvent: Event?, eventSource: String?) {
        guard !handleAsDictionary.isEmpty else { return }

        // set eventRequestId and edge parent request ID on the response event and dispatch data
        let eventData = addEventAndRequestIdToDictionary(handleAsDictionary, requestId: requestId, requestEventId: parentRequestEvent?.id.uuidString)
        dispatchResponseEventWithData(eventData, parentRequestEvent: parentRequestEvent, isErrorResponseEvent: false, eventSource: eventSource)
    }

    /// Iterates over the provided `errorsArray` (the fatal `processResponseOnError` path) and dispatches
    /// each error to the Event Hub, advancing the completion boundary per indexed error. Delegates the
    /// per-error dispatch + `onError` notification to `processError`.
    /// - Parameters:
    ///   - errorsArray: `EdgeResponseError` array containing all the event errors to be processed
    ///   - requestId: the event request identifier, used for logging
    /// - See Also: `logErrorMessage(_ error: [String: Any], isError: Bool, requestId: String)`
    private func dispatchEventErrors(errorsArray: [EdgeResponseError]?, requestId: String) {
        guard let unwrappedErrors = errorsArray, !unwrappedErrors.isEmpty else {
            Log.trace(label: LOG_TAG, "dispatchEventErrors - Received nil/empty errors array, nothing to handle")
            return
        }

        Log.trace(label: LOG_TAG, "dispatchEventErrors - Processing \(unwrappedErrors.count) errors(s) for request id: \(requestId)")
        for error in unwrappedErrors {
            let eventIndex = error.report?.eventIndex

            recordObservedIndex(requestId: requestId, index: eventIndex)
            if NetworkResponseHandler.earlyPerEventCompletionEnabled, let eventIndex = eventIndex {
                sweepCompletions(requestId: requestId, exclusiveUpperBound: eventIndex)
            }

            processError(error, requestId: requestId)
        }
    }

    /// Dispatched a new event with the provided `eventData` as responseContent or as errorResponseContent based on the `isErrorResponseEvent` setting
    /// - Parameters:
    ///   - eventData: Event data to be dispatched, should not be empty
    ///   - parentRequestEvent: The request parent event associated with this response event
    ///   - isErrorResponseEvent: indicates if this should be dispatched as an error or regular response content event
    ///   - eventSource: an optional `String` to be used as the event source.
    ///   If `eventSource` is nil either Constants.EventSource.ERROR_RESPONSE_CONTENT or Constants.EventSource.RESPONSE_CONTENT will be used for the event source depending on `isErrorResponseEvent`
    private func dispatchResponseEventWithData(_ eventData: [String: Any], parentRequestEvent: Event?, isErrorResponseEvent: Bool, eventSource: String?) {
        guard !eventData.isEmpty else { return }
        var source = isErrorResponseEvent ? EdgeConstants.EventSource.ERROR_RESPONSE_CONTENT : EventSource.responseContent
        if let eventSource = eventSource, !eventSource.isEmpty {
            source = eventSource
        }

        let eventName = isErrorResponseEvent ? EdgeConstants.EventName.ERROR_RESPONSE_CONTENT : EdgeConstants.EventName.RESPONSE_CONTENT
        let responseEvent: Event

        if let parentRequestEvent = parentRequestEvent {
            responseEvent = parentRequestEvent.createChainedEvent(name: eventName,
                                                                  type: EventType.edge,
                                                                  source: source,
                                                                  data: eventData)
        } else {
            Log.debug(label: LOG_TAG, "dispatchResponseEventWithData - Parent Event is nil, dispatching response event without chained parent.")
            responseEvent = Event(name: eventName,
                                  type: EventType.edge,
                                  source: source,
                                  data: eventData)
        }

        MobileCore.dispatch(event: responseEvent)
    }

    /// Attaches the provided `requestId` and `requestEventId` (if provided) to the `dictionary` and returns the result
    /// - Parameters:
    ///   - dictionary: data coming from server (an event handle or error or warning)
    ///   - requestId: current request id to be added to data
    ///   - requestEventId: the request event id associated with this data
    private func addEventAndRequestIdToDictionary(_ dictionary: [String: Any], requestId: String, requestEventId: String?) -> [String: Any] {
        var eventData: [String: Any] = dictionary
        eventData[EdgeConstants.EventDataKeys.EDGE_REQUEST_ID] = requestId
        eventData[EdgeConstants.EventDataKeys.REQUEST_EVENT_ID] = requestEventId
        return eventData
    }

    /// If handle is of type "state:store" persist it to Data Store
    /// - Parameter handle: current `EventHandle` to store
    private func handleStoreEventHandle(handle: EdgeEventHandle) {
        let storeResponsePayloadManager = StoreResponsePayloadManager(EdgeConstants.DataStoreKeys.STORE_NAME)

        guard let type = handle.type, EdgeConstants.JsonKeys.Response.EventHandleType.STORE == type else { return }
        guard let payload: [[String: Any]] = handle.payload else { return }

        var storeResponsePayloads: [StoreResponsePayload] = []
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let jsonDecoder = JSONDecoder()
        for storeElement in payload {
            if let storeElementAnyCodable = AnyCodable.from(dictionary: storeElement),
               let data = try? encoder.encode(storeElementAnyCodable),
               let storePayload = try? jsonDecoder.decode(StorePayload.self, from: data) {
                storeResponsePayloads.append(StoreResponsePayload(payload: storePayload))
            }
        }

        storeResponsePayloadManager.saveStorePayloads(storeResponsePayloads)
        if !storeResponsePayloads.isEmpty {
            Log.debug(label: LOG_TAG, "Processed \(storeResponsePayloads.count) store response payload(s)")
        }
    }

    /// If handle is of type "locationHint:result", persist it to the data store
    /// - Parameter handle: current `EventHandle` to process
    private func handleLocationHintHandle(handle: EdgeEventHandle) {
        guard let type = handle.type, EdgeConstants.JsonKeys.Response.EventHandleType.LOCATION_HINT == type else { return }
        guard let payload: [[String: Any]] = handle.payload else { return }

        for locationHint in payload {
            if let scope = locationHint[EdgeConstants.JsonKeys.Response.LocationHint.SCOPE] as? String, scope == "EdgeNetwork" {
                if let hint = locationHint[EdgeConstants.JsonKeys.Response.LocationHint.HINT] as? String, !hint.isEmpty,
                   let ttlSeconds = locationHint[EdgeConstants.JsonKeys.Response.LocationHint.TTL_SECONDS] as? Int {
                    updateLocationHint(hint, TimeInterval(ttlSeconds))
                }

                break
            }
        }
    }

    /// Logs the provided `error` message with the log level set based of `isError`, as follows:
    /// - If isError is true, the message is logged as error.
    /// - If isError is false, the message is logged as warning.
    /// - Parameters:
    ///   - error: `EdgeResponseError` encoded as [String: Any] containing the event error/warning coming from server
    ///   - isError: boolean indicating if this is an error message
    ///   - requestId: the event request identifier, used for logging
    private func logErrorMessage(_ error: [String: Any], isError: Bool, requestId: String) {
        if isError {
            Log.error(label: LOG_TAG, "Received event error for request id (\(requestId)), error details:\n\(error as AnyObject)")
        } else {
            Log.warning(label: LOG_TAG, "Received event error for request id (\(requestId)), error details:\n\(error as AnyObject)")
        }
    }

    /// Determines if we should ignore the store payload response for a given request id.
    /// A store payload should be ignored when a reset happened and the persisted state store was removed while processing a network request, in order to avoid an identity overwrite.
    /// The first network request after reset will update the state store with the new information.
    /// - Parameter requestId: the request id
    /// - Returns: true if we should ignore store payload responses for `requestId`
    private func shouldIgnoreStorePayload(requestId: String) -> Bool {
        if let firstEvent = sentEventsWaitingResponse[requestId]?.first {
            return firstEvent.timestamp < lastResetDate.value
        }

        return false
    }

    /// Loads the reset date from persistence, if not found returns nil
    /// - Returns: the `Date` representing the earliest known reset date, nil if not found
    private func loadResetDateFromPersistence() -> Date? {
        guard let storedResetDate = dataStore.getDouble(key: EdgeConstants.DataStoreKeys.RESET_IDENTITIES_DATE) else { return nil }
        return Date(timeIntervalSince1970: storedResetDate)
    }
}
