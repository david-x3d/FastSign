#include "common.h"
#include "json.h"
#include "mach-o.h"
#include "openssl.h"
#include "signing.h"
#include "macho.h"

ZMachO::ZMachO()
{
	m_pBase = NULL;
	m_sSize = 0;
	m_bCSRealloced = false;
}

ZMachO::~ZMachO()
{
	FreeArchOes();
}

bool ZMachO::Init(const char* szFile)
{
	m_strFile = szFile;
	return OpenFile(szFile);
}

bool ZMachO::InitV(const char* szPath, ...)
{
	FORMAT_V(szPath, szFile);
	return Init(szFile);
}

bool ZMachO::Free()
{
	FreeArchOes();
	return CloseFile();
}

bool ZMachO::NewArchO(uint8_t* pBase, uint32_t uLength)
{
	ZArchO* archo = new ZArchO();
	if (archo->Init(pBase, uLength)) {
		m_arrArchOes.push_back(archo);
		return true;
	}
	m_strError = archo->m_strError;
	delete archo;
	return false;
}

static uint32_t RdBE32(const uint8_t* p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3]; }
static uint32_t RdLE32(const uint8_t* p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
// FASTSIGN: object files and code for another processor (a GPU's) wear a Mach-O header too, but no process on an
// iPhone loads them, so they are resources. `p` holds at least 16 bytes of a thin Mach-O.
static bool IsLoadable(const uint8_t* p)
{
	bool bSwapped = (MH_CIGAM == RdLE32(p) || MH_CIGAM_64 == RdLE32(p));
	uint32_t uCPU = bSwapped ? RdBE32(p + 4) : RdLE32(p + 4), uType = bSwapped ? RdBE32(p + 12) : RdLE32(p + 12);
	uint32_t uFamily = uCPU & 0x00ffffff; // without the 64-bit flags
	return 1 != uType && (7 == uFamily || 12 == uFamily);
}
static bool IsThinMagic(uint32_t m) { return MH_MAGIC == m || MH_CIGAM == m || MH_MAGIC_64 == m || MH_CIGAM_64 == m; }

ZMachO::Kind ZMachO::Classify(const uint8_t* p, size_t size)
{
	if (NULL == p || size < 4) {
		return KIND_NONE;
	}
	uint32_t le = RdLE32(p);
	if (IsThinMagic(le)) {
		return size < sizeof(mach_header) || IsLoadable(p) ? KIND_MACHO : KIND_NONE;
	}
	uint32_t be = RdBE32(p);
	if (0xcafebabf == be || 0xcafebabf == le) {
		return KIND_FAT64;
	}
	if (0xcafebabe != be && 0xcafebabe != le) {
		return KIND_NONE;
	}
	// Fat headers are big-endian on disk (CA FE BA BE); BE BA FE CA means the fields are little-endian.
	bool bBig = (0xcafebabe == be);
	auto rd = [&](const uint8_t* q) { return bBig ? RdBE32(q) : RdLE32(q); };
	if (size < sizeof(fat_header)) {
		return KIND_NONE;
	}
	uint32_t n = rd(p + 4);
	if (0 == n || n > 32) { // Java class files put their version here (0x34 and up)
		return KIND_NONE;
	}
	uint64_t uHeader = sizeof(fat_header) + (uint64_t)n * sizeof(fat_arch);
	if (uHeader > size) {
		return KIND_NONE;
	}
	bool bLoadable = false;
	for (uint32_t i = 0; i < n; i++) {
		const uint8_t* a = p + sizeof(fat_header) + sizeof(fat_arch) * i;
		uint64_t off = rd(a + 8), len = rd(a + 12);
		if (off < uHeader || len < sizeof(mach_header) || off + len > size || !IsThinMagic(RdLE32(p + off))) {
			return KIND_NONE;
		}
		bLoadable |= IsLoadable(p + off);
	}
	return bLoadable ? KIND_MACHO : KIND_NONE;
}

ZMachO::Kind ZMachO::ProbeFile(const char* szPath)
{
	FILE* fp = fopen(szPath, "rb");
	if (NULL == fp) {
		return KIND_NONE;
	}
	uint8_t head[sizeof(mach_header)] = { 0 };
	size_t got = fread(head, 1, sizeof(head), fp);
	fclose(fp);
	if (got < 4) {
		return KIND_NONE;
	}
	Kind k = Classify(head, IsThinMagic(RdLE32(head)) ? got : 4);
	uint32_t be = RdBE32(head), le = RdLE32(head);
	if (KIND_NONE == k && (0xcafebabe == be || 0xcafebabe == le)) {
		size_t sSize = 0;
		uint8_t* pBase = (uint8_t*)ZFile::MapFile(szPath, 0, 0, &sSize, true);
		if (NULL != pBase) {
			k = Classify(pBase, sSize);
			ZFile::UnmapFile(pBase, sSize);
		}
	}
	return k;
}

void ZMachO::FreeArchOes()
{
	for (size_t i = 0; i < m_arrArchOes.size(); i++) {
		ZArchO* archo = m_arrArchOes[i];
		delete archo;
	}
	m_pBase = NULL;
	m_sSize = 0;
	m_arrArchOes.clear();
}

bool ZMachO::OpenFile(const char* szPath)
{
	FreeArchOes();
	m_strError.clear();

	m_sSize = 0;
	m_pBase = (uint8_t*)ZFile::MapFile(szPath, 0, 0, &m_sSize, false);
	if (NULL == m_pBase) {
		m_strError = "couldn't open the file";
		return false;
	}
	// FASTSIGN (B29, B36): validate before trusting nfat_arch and the slice offsets.
	Kind k = Classify(m_pBase, m_sSize);
	if (KIND_FAT64 == k) {
		m_strError = "uses a 64-bit fat header (FAT_MAGIC_64), which FastSign can't sign yet";
		return false;
	}
	if (KIND_NONE == k) {
		m_strError = "isn't a Mach-O file";
		return false;
	}
	uint32_t magic = *((uint32_t*)m_pBase);
	if (FAT_CIGAM == magic || FAT_MAGIC == magic) {
		fat_header* pFatHeader = (fat_header*)m_pBase;
		int nFatArch = (FAT_MAGIC == magic) ? pFatHeader->nfat_arch : LE(pFatHeader->nfat_arch);
		for (int i = 0; i < nFatArch; i++) {
			fat_arch* pFatArch = (fat_arch*)(m_pBase + sizeof(fat_header) + sizeof(fat_arch) * i);
			uint8_t* pArchBase = m_pBase + ((FAT_MAGIC == magic) ? pFatArch->offset : LE(pFatArch->offset));
			uint32_t uArchLength = (FAT_MAGIC == magic) ? pFatArch->size : LE(pFatArch->size);
			if (!NewArchO(pArchBase, uArchLength)) {
				m_strError = "slice " + std::to_string(i) + ": " + m_strError;
				return false;
			}
		}
	} else {
		if (m_sSize > UINT32_MAX) {
			m_strError = "is larger than 4 GB";
			return false;
		}
		if (!NewArchO(m_pBase, (uint32_t)m_sSize)) {
			return false;
		}
	}

	return (!m_arrArchOes.empty());
}

bool ZMachO::CloseFile()
{
	if (NULL == m_pBase || m_sSize <= 0) {
		return false;
	}

	if (!ZFile::UnmapFile((void*)m_pBase, m_sSize)) {
		ZLog::ErrorV(">>> CodeSign write(munmap) failed! Error: %p, %lu, %s\n", m_pBase, m_sSize, strerror(errno));
		return false;
	}
	return true;
}

void ZMachO::PrintInfo()
{
	for (size_t i = 0; i < m_arrArchOes.size(); i++) {
		ZArchO* archo = m_arrArchOes[i];
		archo->PrintInfo();
	}
}

bool ZMachO::CheckSignature() const
{
	return std::all_of(m_arrArchOes.cbegin(), m_arrArchOes.cend(), 
		[](ZArchO const * archo) {
			return archo->IsSigned();
		}
	);
}

bool ZMachO::Sign(ZSignAsset* pSignAsset, bool bForce, string strBundleId, string strInfoSHA1, string strInfoSHA256, const string& strCodeResourcesData)
{
	if (NULL == m_pBase || m_arrArchOes.empty()) {
		return false;
	}

	for (size_t i = 0; i < m_arrArchOes.size(); i++) {
		ZArchO* archo = m_arrArchOes[i];
		if (strBundleId.empty()) {
			jvalue jvInfo;
			jvInfo.read_plist(archo->m_strInfoPlist);
			strBundleId = jvInfo["CFBundleIdentifier"].as_cstr();
			if (strBundleId.empty()) {
				strBundleId = ZUtil::GetBaseName(m_strFile.c_str());
			}
		}

		if (strInfoSHA1.empty() || strInfoSHA256.empty()) {
			if (archo->m_strInfoPlist.empty()) {
				strInfoSHA1.append(20, 0);
				strInfoSHA256.append(32, 0);
			} else {
				ZSHA::SHA(archo->m_strInfoPlist, strInfoSHA1, strInfoSHA256);
			}
		}

		if (!archo->Sign(pSignAsset, bForce, strBundleId, strInfoSHA1, strInfoSHA256, strCodeResourcesData)) {
			if (!archo->m_bEnoughSpace && !m_bCSRealloced) {
				m_bCSRealloced = true;
				if (ReallocCodeSignSpace()) {
					return Sign(pSignAsset, bForce, strBundleId, strInfoSHA1, strInfoSHA256, strCodeResourcesData);
				}
			}
			if (m_strError.empty()) {
				m_strError = "signing failed";
			}
			return false;
		}
	}

	return CloseFile();
}

bool ZMachO::ReallocCodeSignSpace()
{
	ZLog::Warn(">>> Realloc CodeSignature space... \n");

	vector<uint32_t> arrMachOesSizes;
	for (size_t i = 0; i < m_arrArchOes.size(); i++) {
		string strNewArchOFile;
		ZUtil::StringFormatV(strNewArchOFile, "%s.archo.%d", m_strFile.c_str(), i);
		uint32_t uNewLength = m_arrArchOes[i]->ReallocCodeSignSpace(strNewArchOFile);
		if (uNewLength <= 0) {
			// FASTSIGN (B40): say why and where (path last, so the C API can split it off).
			m_strError = m_arrArchOes[i]->m_strError.empty() ? "couldn't make room for the code signature" : m_arrArchOes[i]->m_strError;
			if (m_arrArchOes.size() > 1) {
				m_strError = "slice " + std::to_string(i) + ": " + m_strError;
			}
			ZLog::ErrorV(">>> Can't sign, %s: %s\n", m_strError.c_str(), m_strFile.c_str());
			for (size_t j = 0; j < i; j++) {
				ZFile::RemoveFileV("%s.archo.%d", m_strFile.c_str(), (int)j);
			}
			return false;
		}
		arrMachOesSizes.push_back(uNewLength);
	}
	ZLog::Warn(">>> Success!\n");

	if (1 == m_arrArchOes.size()) {
		CloseFile();
		ZFile::RemoveFile(m_strFile.c_str());
		string strNewArchOFile = m_strFile + ".archo.0";
		if (0 == rename(strNewArchOFile.c_str(), m_strFile.c_str())) {
			return OpenFile(m_strFile.c_str());
		}
	} else { //fat
		uint32_t uAlign = 16384;
		vector<fat_arch> arrArches;
		fat_header fath = *((fat_header*)m_pBase);
		int nFatArch = (FAT_MAGIC == fath.magic) ? fath.nfat_arch : LE(fath.nfat_arch);
		for (int i = 0; i < nFatArch; i++) {
			fat_arch arch = *((fat_arch*)(m_pBase + sizeof(fat_header) + sizeof(fat_arch) * i));
			arrArches.push_back(arch);
		}
		CloseFile();

		if (arrArches.size() != m_arrArchOes.size()) {
			return false;
		}

		uint32_t uFatHeaderSize = sizeof(fat_header) + (uint32_t)arrArches.size() * sizeof(fat_arch);
		uint32_t uPadding1 = (uAlign - uFatHeaderSize % uAlign);
		uint32_t uOffset = uFatHeaderSize + uPadding1;
		for (size_t i = 0; i < arrArches.size(); i++) {
			fat_arch& arch = arrArches[i];
			uint32_t& uMachOSize = arrMachOesSizes[i];

			arch.align = (FAT_MAGIC == fath.magic) ? 14 : BE((uint32_t)14);
			arch.offset = (FAT_MAGIC == fath.magic) ? uOffset : BE(uOffset);
			arch.size = (FAT_MAGIC == fath.magic) ? uMachOSize : BE(uMachOSize);

			uOffset += uMachOSize;
			uOffset = uOffset + (uAlign - uOffset % uAlign);
		}

		string strNewFatMachOFile = m_strFile + ".fato";

		string strFatHeader;
		strFatHeader.append((const char*)&fath, sizeof(fat_header));
		for (size_t i = 0; i < arrArches.size(); i++) {
			fat_arch& arch = arrArches[i];
			strFatHeader.append((const char*)&arch, sizeof(fat_arch));
		}

		string strPadding1;
		strPadding1.append(uPadding1, 0);

		// FASTSIGN (B22): every write is checked. Upstream ignored them, so a full disk renamed a truncated fat
		// file over the original and signing carried on. The original is only removed once the new file is whole.
		auto fail = [&](size_t from) {
			ZFile::RemoveFile(strNewFatMachOFile.c_str());
			for (size_t j = from; j < arrArches.size(); j++) {
				ZFile::RemoveFileV("%s.archo.%d", m_strFile.c_str(), (int)j);
			}
			m_strError = "couldn't write the re-laid-out file";
			ZLog::ErrorV(">>> Can't sign, %s: %s\n", m_strError.c_str(), m_strFile.c_str());
			return false;
		};
		if (!ZFile::AppendFile(strNewFatMachOFile.c_str(), strFatHeader) || !ZFile::AppendFile(strNewFatMachOFile.c_str(), strPadding1)) {
			return fail(0);
		}

		for (size_t i = 0; i < arrArches.size(); i++) {
			size_t sSize = 0;
			string strNewArchOFile = m_strFile + ".archo." + std::to_string(i);
			uint8_t* pData = (uint8_t*)ZFile::MapFile(strNewArchOFile.c_str(), 0, 0, &sSize, true);
			if (NULL == pData) {
				return fail(i);
			}
			string strPadding;
			strPadding.append((uAlign - sSize % uAlign), 0);

			bool bOK = ZFile::AppendFile(strNewFatMachOFile.c_str(), (const char*)pData, sSize) &&
				ZFile::AppendFile(strNewFatMachOFile.c_str(), strPadding);

			ZFile::UnmapFile((void*)pData, sSize);
			if (!bOK) {
				return fail(i);
			}
			ZFile::RemoveFile(strNewArchOFile.c_str());
		}

		ZFile::RemoveFile(m_strFile.c_str());
		if (0 == rename(strNewFatMachOFile.c_str(), m_strFile.c_str())) {
			return OpenFile(m_strFile.c_str());
		}
	}

	return false;
}

bool ZMachO::InjectDylib(bool bWeakInject, const char* szDylibFile)
{
	ZLog::WarnV(">>> InjectDylib: %s %s... \n", szDylibFile, bWeakInject ? "(weak)" : "");

	vector<uint32_t> arrMachOesSizes;
	for (size_t i = 0; i < m_arrArchOes.size(); i++) {
		if (!m_arrArchOes[i]->InjectDylib(bWeakInject, szDylibFile)) {
			ZLog::Error(">>> Failed!\n");
			return false;
		}
	}
	ZLog::Warn(">>> Success!\n");
	return true;
}

void ZMachO::RemoveDylibs(const set<string>& setDylibs)
{
	for (size_t i = 0; i < m_arrArchOes.size(); i++) {
		m_arrArchOes[i]->RemoveDylibs(setDylibs);
	}
}
