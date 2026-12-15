//
//  LongComputingTests.swift
//

import Testing

/// Holds the suites that compute for long, so that they run one after the
/// other. At the same time they would take every thread, and tests that wait
/// for work on another thread would run out of time.
@Suite(.serialized) enum LongComputingTests {}
