#pragma once
#include "common.h"

class ZLog
{
public:
	enum eLogType
	{
		E_NONE = 0,
		E_ERROR = 1,
		E_WARN = 2,
		E_INFO = 3,
		E_DEBUG = 4
	};

public:
	static bool IsDebug() { return (E_DEBUG == g_nLogLevel); }
	static void Print(const char* szLog);
	static void PrintV(const char* szFormat, ...);
	static void Debug(const char* szLog);
	static void DebugV(const char* szFormat, ...);
	static bool Warn(const char* szLog);
	static bool WarnV(const char* szFormat, ...);
	static bool Error(const char* szLog);
	static bool ErrorV(const char* szFormat, ...);
	static bool Success(const char* szLog);
	static bool SuccessV(const char* szFormat, ...);
	static bool PrintResult(bool bSuccess, const char* szLog);
	static bool PrintResultV(bool bSuccess, const char* szFormat, ...);
	static void Print(int nLevel, const char* szLog);
	static void PrintV(int nLevel, const char* szFormat, ...);
	static void SetLogLever(int nLogLevel) { g_nLogLevel = nLogLevel; }
	// FASTSIGN: route every message to a sink instead of stdout (library use). nLevel is an eLogType.
	typedef void (*LogSink)(int nLevel, const char* szLog, void* pCtx);
	static void SetSink(LogSink pSink, void* pCtx) { g_pSink = pSink; g_pSinkCtx = pCtx; }

	// FASTSIGN: nothing this thread logs goes anywhere while one of these exists (the flash signer, whose messages
	// must not land in the sink of a classic signing on another thread).
	class Quiet { public: Quiet() { t_nQuiet++; } ~Quiet() { t_nQuiet--; } };

private:
	static thread_local int t_nQuiet;
	static void _Print(const char* szLog, int nColor = 0);
	static int g_nLogLevel;
	static LogSink g_pSink;
	static void* g_pSinkCtx;
};
