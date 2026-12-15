#pragma once
#include "archo.h"

class ZMachO
{
public:
	ZMachO();
	~ZMachO();

public:
	bool Init(const char* szFile);
	bool InitV(const char* szPath, ...);
	bool Free();
	void PrintInfo();
	bool CheckSignature() const;
	bool Sign(ZSignAsset* pSignAsset,
				bool bForce, 
				string strBundleId, 
				string strInfoSHA1, 
				string strInfoSHA256, 
				const string& strCodeResourcesData);
	bool InjectDylib(bool bWeakInject, const char* szDylibFile);
	void RemoveDylibs(const set<string>& setDylibs);

	// FASTSIGN (B29, B36): what a file is, from its header. A CA FE BA BE file whose fat header doesn't hold
	// up (Java class, truncated fat file) is NONE, so it is sealed as a resource instead of crashing zsign.
	enum Kind { KIND_NONE = 0, KIND_MACHO = 1, KIND_FAT64 = 2 };
	static Kind Classify(const uint8_t* p, size_t size);
	static Kind ProbeFile(const char* szPath);

public:
	string			m_strError;		// FASTSIGN (B40): why Init or Sign failed (no path; the caller adds it)

private:
	bool OpenFile(const char* szPath);
	bool CloseFile();

	bool NewArchO(uint8_t* pBase, uint32_t uLength);
	void FreeArchOes();
	bool ReallocCodeSignSpace();

private:
	size_t			m_sSize;
	string			m_strFile;
	uint8_t*		m_pBase;
	bool			m_bCSRealloced;
	vector<ZArchO*> m_arrArchOes;
};
