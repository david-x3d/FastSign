// Contract.swift uses URLRequest/URLSession, which live in FoundationNetworking on Linux.
#if canImport(FoundationNetworking)
@_exported import FoundationNetworking
#endif
