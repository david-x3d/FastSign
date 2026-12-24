#include "common.h"
#include "json.h"
#include "archo.h"
#include "signing.h"

ZArchO::ZArchO()
{
	m_pBase = NULL;
	m_uLength = 0;
	m_uCodeLength = 0;
	m_pSignBase = NULL;
	m_uSignLength = 0;
	m_pHeader = NULL;
	m_uHeaderSize = 0;
	m_uFileType = 0;
	m_bEncrypted = false;
	m_b64Bit = false;
	m_bBigEndian = false;
	m_bEnoughSpace = true;
	m_pCodeSignSegment = NULL;
	m_pLinkEditSegment = NULL;
	m_uLoadCommandsFreeSpace = 0;
	m_uExecSegLimit = 0;
}

bool ZArchO::Init(uint8_t* pBase, uint32_t uLength)
{
	// FASTSIGN: every offset is bounds-checked before it is used, failures say why in
	// m_strError, and the load command free space is measured to the first byte of section or segment data,
	// not to __text only.
	m_strError.clear();
	if (NULL == pBase || uLength < sizeof(mach_header)) {
		m_strError = "too short for a Mach-O header";
		return false;
	}

	m_pBase = pBase;
	m_uLength = uLength;
	m_uCodeLength = (uLength % 16 == 0) ? uLength : uLength + 16 - (uLength % 16);
	m_pHeader = (mach_header*)m_pBase;
	if (MH_MAGIC != m_pHeader->magic && MH_CIGAM != m_pHeader->magic && MH_MAGIC_64 != m_pHeader->magic && MH_CIGAM_64 != m_pHeader->magic) {
		m_strError = "not a Mach-O header";
		return false;
	}

	m_uFileType = BO(m_pHeader->filetype);
	m_b64Bit = (MH_MAGIC_64 == m_pHeader->magic || MH_CIGAM_64 == m_pHeader->magic) ? true : false;
	m_bBigEndian = (MH_CIGAM == m_pHeader->magic || MH_CIGAM_64 == m_pHeader->magic) ? true : false;
	m_uHeaderSize = m_b64Bit ? sizeof(mach_header_64) : sizeof(mach_header);

	uint64_t uCmdsEnd = (uint64_t)m_uHeaderSize + BO(m_pHeader->sizeofcmds);
	if (uLength < m_uHeaderSize || uCmdsEnd > uLength) {
		m_strError = "the load commands run past the end of the file (truncated?)";
		return false;
	}

	uint64_t uFirstData = UINT64_MAX;
	auto noteData = [&](uint64_t off, uint64_t size) {
		if (off > 0 && size > 0 && off < uFirstData) {
			uFirstData = off;
		}
	};
	auto isZeroFill = [](uint32_t flags) {
		uint32_t type = flags & 0xff;
		return 0x1 == type || 0xc == type || 0x12 == type; // S_ZEROFILL, S_GB_ZEROFILL, S_THREAD_LOCAL_ZEROFILL
	};

	uint8_t* pLoadCommand = m_pBase + m_uHeaderSize;
	uint8_t* pCmdsEnd = m_pBase + uCmdsEnd;
	for (uint32_t i = 0; i < BO(m_pHeader->ncmds); i++) {
		if (pLoadCommand + sizeof(load_command) > pCmdsEnd) {
			m_strError = "load command " + std::to_string(i) + " runs past the load command area";
			return false;
		}
		load_command* plc = (load_command*)pLoadCommand;
		uint32_t uCmdSize = BO(plc->cmdsize);
		if (uCmdSize < sizeof(load_command) || pLoadCommand + uCmdSize > pCmdsEnd) {
			m_strError = "load command " + std::to_string(i) + " has a bad size";
			return false;
		}
		switch (BO(plc->cmd)) {
		case LC_SEGMENT:
		{
			segment_command* seglc = (segment_command*)pLoadCommand;
			if (uCmdSize < sizeof(segment_command) || (uint64_t)BO(seglc->nsects) * sizeof(section) > uCmdSize - sizeof(segment_command)) {
				m_strError = "a segment load command is damaged";
				return false;
			}
			if (0 != strncmp("__TEXT", seglc->segname, 16)) {
				noteData(BO(seglc->fileoff), BO(seglc->filesize));
			}
			for (uint32_t j = 0; j < BO(seglc->nsects); j++) {
				section* sect = (section*)((pLoadCommand + sizeof(segment_command)) + sizeof(section) * j);
				if (!isZeroFill(BO(sect->flags))) {
					noteData(BO(sect->offset), BO(sect->size));
				}
			}
			if (0 == strncmp("__TEXT", seglc->segname, 16)) {
				m_uExecSegLimit = BO(seglc->vmsize);
				for (uint32_t j = 0; j < BO(seglc->nsects); j++) {
					section* sect = (section*)((pLoadCommand + sizeof(segment_command)) + sizeof(section) * j);
					if (0 == strncmp("__info_plist", sect->sectname, 16)) {
						if ((uint64_t)BO(sect->offset) + BO(sect->size) > uLength) {
							m_strError = "the embedded Info.plist section lies outside the file";
							return false;
						}
						m_strInfoPlist.append((const char*)m_pBase + BO(sect->offset), BO(sect->size));
					}
				}
			} else if (0 == strncmp("__LINKEDIT", seglc->segname, 16)) {
				m_pLinkEditSegment = pLoadCommand;
			}
		}
		break;
		case LC_SEGMENT_64:
		{
			segment_command_64* seglc = (segment_command_64*)pLoadCommand;
			if (uCmdSize < sizeof(segment_command_64) || (uint64_t)BO(seglc->nsects) * sizeof(section_64) > uCmdSize - sizeof(segment_command_64)) {
				m_strError = "a segment load command is damaged";
				return false;
			}
			if (0 != strncmp("__TEXT", seglc->segname, 16)) {
				noteData(BO((uint32_t)seglc->fileoff), BO((uint32_t)seglc->filesize));
			}
			for (uint32_t j = 0; j < BO(seglc->nsects); j++) {
				section_64* sect = (section_64*)((pLoadCommand + sizeof(segment_command_64)) + sizeof(section_64) * j);
				if (!isZeroFill(BO(sect->flags))) {
					noteData(BO(sect->offset), BO((uint32_t)sect->size));
				}
			}
			if (0 == strncmp("__TEXT", seglc->segname, 16)) {
				m_uExecSegLimit = seglc->vmsize;
				for (uint32_t j = 0; j < BO(seglc->nsects); j++) {
					section_64* sect = (section_64*)((pLoadCommand + sizeof(segment_command_64)) + sizeof(section_64) * j);
					if (0 == strncmp("__info_plist", sect->sectname, 16)) {
						if ((uint64_t)BO(sect->offset) + BO((uint32_t)sect->size) > uLength) {
							m_strError = "the embedded Info.plist section lies outside the file";
							return false;
						}
						m_strInfoPlist.append((const char*)m_pBase + BO(sect->offset), BO((uint32_t)sect->size));
					}
				}
			} else if (0 == strncmp("__LINKEDIT", seglc->segname, 16)) {
				m_pLinkEditSegment = pLoadCommand;
			}
		}
		break;
		case LC_ENCRYPTION_INFO:
		case LC_ENCRYPTION_INFO_64:
		{
			encryption_info_command* crypt_cmd = (encryption_info_command*)pLoadCommand;
			if (uCmdSize < sizeof(encryption_info_command)) {
				m_strError = "an encryption load command is damaged";
				return false;
			}
			if (BO(crypt_cmd->cryptid) >= 1) {
				m_bEncrypted = true;
			}
		}
		break;
		case LC_CODE_SIGNATURE:
		{
			codesignature_command* pcslc = (codesignature_command*)pLoadCommand;
			if (uCmdSize < sizeof(codesignature_command) || BO(pcslc->dataoff) > uLength) {
				m_strError = "the code signature load command points outside the file";
				return false;
			}
			m_pCodeSignSegment = pLoadCommand;
			m_uCodeLength = BO(pcslc->dataoff);
			m_pSignBase = m_pBase + m_uCodeLength;
			m_uSignLength = ((uint64_t)m_uCodeLength + 12 <= uLength) ? ZSign::GetCodeSignatureLength(m_pSignBase) : 0;
		}
		break;
		}

		pLoadCommand += uCmdSize;
	}

	if (UINT64_MAX != uFirstData && uFirstData > uCmdsEnd) {
		m_uLoadCommandsFreeSpace = (uint32_t)(uFirstData - uCmdsEnd);
	}
	return true;
}

const char* ZArchO::GetArch(int cpuType, int cpuSubType)
{
	switch (cpuType) {
	case CPU_TYPE_ARM:
	{
		switch (cpuSubType) {
		case CPU_SUBTYPE_ARM_V6:
			return "armv6";
			break;
		case CPU_SUBTYPE_ARM_V7:
			return "armv7";
			break;
		case CPU_SUBTYPE_ARM_V7S:
			return "armv7s";
			break;
		case CPU_SUBTYPE_ARM_V7K:
			return "armv7k";
			break;
		case CPU_SUBTYPE_ARM_V8:
			return "armv8";
			break;
		}
	}
	break;
	case CPU_TYPE_ARM64:
	{
		switch (cpuSubType) {
		case CPU_SUBTYPE_ARM64_ALL:
			return "arm64";
			break;
		case CPU_SUBTYPE_ARM64_V8:
			return "arm64v8";
			break;
		case 2:
			return "arm64e";
			break;
		}
	}
	break;
	case CPU_TYPE_ARM64_32:
	{
		switch (cpuSubType) {
		case CPU_SUBTYPE_ARM64_ALL:
			return "arm64_32";
			break;
		case CPU_SUBTYPE_ARM64_32_V8:
			return "arm64e_32";
			break;
		}
	}
	break;
	case CPU_TYPE_X86:
	{
		return "x86_32";
	}
	break;
	case CPU_TYPE_X86_64:
	{
		return "x86_64";
	}
	break;
	}
	return "unknown";
}

const char* ZArchO::GetFileType(uint32_t uFileType)
{
	switch (uFileType) {
	case MH_OBJECT:
		return "MH_OBJECT";
		break;
	case MH_EXECUTE:
		return "MH_EXECUTE";
		break;
	case MH_FVMLIB:
		return "MH_FVMLIB";
		break;
	case MH_CORE:
		return "MH_CORE";
		break;
	case MH_PRELOAD:
		return "MH_PRELOAD";
		break;
	case MH_DYLIB:
		return "MH_DYLIB";
		break;
	case MH_DYLINKER:
		return "MH_DYLINKER";
		break;
	case MH_BUNDLE:
		return "MH_BUNDLE";
		break;
	case MH_DYLIB_STUB:
		return "MH_DYLIB_STUB";
		break;
	case MH_DSYM:
		return "MH_DSYM";
		break;
	case MH_KEXT_BUNDLE:
		return "MH_KEXT_BUNDLE";
		break;
	}
	return "MH_UNKNOWN";
}

uint32_t ZArchO::BO(uint32_t uValue)
{
	return m_bBigEndian ? LE(uValue) : uValue;
}

bool ZArchO::IsExecute()
{
	if (NULL != m_pHeader) {
		return (MH_EXECUTE == BO(m_pHeader->filetype));
	}
	return false;
}

bool ZArchO::IsSigned() const 
{
	if (NULL == m_pSignBase || m_uSignLength <= 0) {
		ZLog::PrintV("File is not signed.\n");
		return false;
	}
	
	ZLog::PrintV("File is signed.\n");
	return true;
}

void ZArchO::PrintInfo()
{
	if (NULL == m_pHeader) {
		return;
	}

	ZLog::Print("------------------------------------------------------------------\n");
	ZLog::Print(">>> MachO Info: \n");
	ZLog::PrintV("\tFileType: \t%s\n", GetFileType(BO(m_pHeader->filetype)));
	ZLog::PrintV("\tTotalSize: \t%u (%s)\n", m_uLength, ZUtil::FormatSize(m_uLength).c_str());
	ZLog::PrintV("\tPlatform: \t%u\n", m_b64Bit ? 64 : 32);
	ZLog::PrintV("\tCPUArch: \t%s\n", GetArch(BO(m_pHeader->cputype), BO(m_pHeader->cpusubtype)));
	ZLog::PrintV("\tCPUType: \t0x%x\n", BO(m_pHeader->cputype));
	ZLog::PrintV("\tCPUSubType: \t0x%x\n", BO(m_pHeader->cpusubtype));
	ZLog::PrintV("\tBigEndian: \t%d\n", m_bBigEndian);
	ZLog::PrintV("\tEncrypted: \t%d\n", m_bEncrypted);
	ZLog::PrintV("\tCommandCount: \t%d\n", BO(m_pHeader->ncmds));
	ZLog::PrintV("\tCodeLength: \t%d (%s)\n", m_uCodeLength, ZUtil::FormatSize(m_uCodeLength).c_str());
	ZLog::PrintV("\tSignLength: \t%d (%s)\n", m_uSignLength, ZUtil::FormatSize(m_uSignLength).c_str());
	ZLog::PrintV("\tSpareLength: \t%d (%s)\n", m_uLength - m_uCodeLength - m_uSignLength, ZUtil::FormatSize(m_uLength - m_uCodeLength - m_uSignLength).c_str());

	uint8_t* pLoadCommand = m_pBase + m_uHeaderSize;
	for (uint32_t i = 0; i < BO(m_pHeader->ncmds); i++) {
		load_command* plc = (load_command*)pLoadCommand;
		if (LC_VERSION_MIN_IPHONEOS == BO(plc->cmd)) {
			ZLog::PrintV("\tMIN_IPHONEOS: \t0x%x\n", *((uint32_t*)(pLoadCommand + sizeof(load_command))));
		} else if (LC_RPATH == BO(plc->cmd)) {
			ZLog::PrintV("\tLC_RPATH: \t%s\n", (char*)(pLoadCommand + sizeof(load_command) + 4));
		}
		pLoadCommand += BO(plc->cmdsize);
	}

	bool bHasWeakDylib = false;
	ZLog::PrintV("\tLC_LOAD_DYLIB: \n");
	pLoadCommand = m_pBase + m_uHeaderSize;
	for (uint32_t i = 0; i < BO(m_pHeader->ncmds); i++) {
		load_command* plc = (load_command*)pLoadCommand;
		if (LC_LOAD_DYLIB == BO(plc->cmd)) {
			dylib_command* dlc = (dylib_command*)pLoadCommand;
			const char* szDylib = (const char*)(pLoadCommand + BO(dlc->dylib.name.offset));
			ZLog::PrintV("\t\t\t%s\n", szDylib);
		} else if (LC_LOAD_WEAK_DYLIB == BO(plc->cmd)) {
			bHasWeakDylib = true;
		}
		pLoadCommand += BO(plc->cmdsize);
	}

	if (bHasWeakDylib) {
		ZLog::PrintV("\tLC_LOAD_WEAK_DYLIB: \n");
		pLoadCommand = m_pBase + m_uHeaderSize;
		for (uint32_t i = 0; i < BO(m_pHeader->ncmds); i++) {
			load_command* plc = (load_command*)pLoadCommand;
			if (LC_LOAD_WEAK_DYLIB == BO(plc->cmd)) {
				dylib_command* dlc = (dylib_command*)pLoadCommand;
				const char* szDylib = (const char*)(pLoadCommand + BO(dlc->dylib.name.offset));
				ZLog::PrintV("\t\t\t%s (weak)\n", szDylib);
			}
			pLoadCommand += BO(plc->cmdsize);
		}
	}

	if (!m_strInfoPlist.empty()) {
		ZLog::Print("\n>>> Embedded Info.plist: \n");
		ZLog::PrintV("\tlength: \t%lu\n", m_strInfoPlist.size());

		string strInfoPlist = m_strInfoPlist;
		ZUtil::StringReplace(strInfoPlist, "\n", "\n\t\t\t");
		ZLog::PrintV("\tcontent: \t%s\n", strInfoPlist.c_str());

		ZSHA::PrintData1("\tSHA-1:  \t", m_strInfoPlist);
		ZSHA::PrintData256("\tSHA-256:\t", m_strInfoPlist);
	}

	if (NULL == m_pSignBase || m_uSignLength <= 0) {
		ZLog::Warn(">>> Can't find CodeSignature segment!\n");
	} else {
		ZSign::ParseCodeSignature(m_pSignBase);
	}

	ZLog::Print("------------------------------------------------------------------\n");
}

bool ZArchO::BuildCodeSignature(ZSignAsset* pSignAsset, 
	bool bForce, 
	const string& strBundleId, 
	const string& strInfoSHA1, 
	const string& strInfoSHA256, 
	const string& strCodeResourcesSHA1, 
	const string& strCodeResourcesSHA256, 
	string& strOutput)
{
	string strRequirementsSlot;
	string strEntitlementsSlot;
	string strDerEntitlementsSlot;

	string strEmptyEntitlements = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict/>\n</plist>\n";
	ZSign::SlotBuildRequirements(strBundleId, pSignAsset->m_strSubjectCN, strRequirementsSlot);
	ZSign::SlotBuildEntitlements(IsExecute() ? pSignAsset->m_strEntitleData : strEmptyEntitlements, strEntitlementsSlot);
	ZSign::SlotBuildDerEntitlements(IsExecute() ? pSignAsset->m_strEntitleData : "", strDerEntitlementsSlot);

	string strRequirementsSlotSHA1;
	string strRequirementsSlotSHA256;
	if (strRequirementsSlot.empty()) { //empty
		strRequirementsSlotSHA1.append(20, 0);
		strRequirementsSlotSHA256.append(32, 0);
	} else {
		ZSHA::SHA(strRequirementsSlot, strRequirementsSlotSHA1, strRequirementsSlotSHA256);
	}

	string strEntitlementsSlotSHA1;
	string strEntitlementsSlotSHA256;
	if (strEntitlementsSlot.empty()) { //empty
		strEntitlementsSlotSHA1.append(20, 0);
		strEntitlementsSlotSHA256.append(32, 0);
	} else {
		ZSHA::SHA(strEntitlementsSlot, strEntitlementsSlotSHA1, strEntitlementsSlotSHA256);
	}

	string strDerEntitlementsSlotSHA1;
	string strDerEntitlementsSlotSHA256;
	if (strDerEntitlementsSlot.empty()) { //empty
		strDerEntitlementsSlotSHA1.append(20, 0);
		strDerEntitlementsSlotSHA256.append(32, 0);
	} else {
		ZSHA::SHA(strDerEntitlementsSlot, strDerEntitlementsSlotSHA1, strDerEntitlementsSlotSHA256);
	}

	uint8_t* pCodeSlots1Data = NULL;
	uint8_t* pCodeSlots256Data = NULL;
	uint32_t uCodeSlots1DataLength = 0;
	uint32_t uCodeSlots256DataLength = 0;
	if (!bForce) {
		ZSign::GetCodeSignatureExistsCodeSlotsData(m_pSignBase, pCodeSlots1Data, uCodeSlots1DataLength, pCodeSlots256Data, uCodeSlots256DataLength);
	}

	uint64_t uExecSegFlags = 0;
	if (MH_EXECUTE == m_uFileType) {
		// MAIN_BINARY must be set on the main executable for any signature flavour
		// (ad-hoc, single-binary, or full CMS). Without it, codesign --verify on
		// macOS rejects the signature as "invalid".
		uExecSegFlags = CS_EXECSEG_MAIN_BINARY;
	}

	// ALLOW_UNSIGNED is a development-only flag. It must be set *only* when
	// get-task-allow is actually true (debug build), not merely present in
	// the entitlements plist. Distribution profiles include
	// <key>get-task-allow</key><false/> and must keep this flag cleared -- Apple
	// codesign never sets ALLOW_UNSIGNED for such signatures.
	if (!strEntitlementsSlot.empty()) {
		const char* pEnt = strEntitlementsSlot.data() + 8; // skip blob header
		const char* pKey = strstr(pEnt, "<key>get-task-allow</key>");
		if (NULL != pKey) {
			const char* pTrue  = strstr(pKey, "<true/>");
			const char* pFalse = strstr(pKey, "<false/>");
			if (NULL != pTrue && (NULL == pFalse || pTrue < pFalse)) {
				uExecSegFlags |= CS_EXECSEG_ALLOW_UNSIGNED;
			}
		}
	}

	string strCodeDirectorySlot;
	string strAltnateCodeDirectorySlot;
	if (!pSignAsset->m_bSHA256Only) {
		if (!ZSign::SlotBuildCodeDirectory(false,
			m_pBase,
			m_uCodeLength,
			pCodeSlots1Data,
			uCodeSlots1DataLength,
			m_uExecSegLimit,
			uExecSegFlags,
			strBundleId,
			pSignAsset->m_strTeamId,
			strInfoSHA1,
			strRequirementsSlotSHA1,
			strCodeResourcesSHA1,
			strEntitlementsSlotSHA1,
			strDerEntitlementsSlotSHA1,
			IsExecute(),
			pSignAsset->m_bAdhoc,
			strCodeDirectorySlot)) {
			ZLog::Error(">>> Build SHA1 CodeDirectory failed!\n");
			return false;
		}
	}

	if (!ZSign::SlotBuildCodeDirectory(true,
		m_pBase,
		m_uCodeLength,
		pCodeSlots256Data,
		uCodeSlots256DataLength,
		m_uExecSegLimit,
		uExecSegFlags,
		strBundleId,
		pSignAsset->m_strTeamId,
		strInfoSHA256,
		strRequirementsSlotSHA256,
		strCodeResourcesSHA256,
		strEntitlementsSlotSHA256,
		strDerEntitlementsSlotSHA256,
		IsExecute(),
		pSignAsset->m_bAdhoc,
		strAltnateCodeDirectorySlot)) {
		ZLog::Error(">>> Build SHA256 CodeDirectory failed!\n");
		return false;
	}
	if (pSignAsset->m_bSHA256Only) {
		// SHA256-based code directory is usually the alternate; however, make it the primary (and only)
		// code directory if `m_bUseSHA256Only == true`.
		strAltnateCodeDirectorySlot.swap(strCodeDirectorySlot);
	}

	string strCMSSignatureSlot;
	if (!pSignAsset->m_bAdhoc) { //adhoc remove cms signature slot
		if (!ZSign::SlotBuildCMSSignature(pSignAsset, strCodeDirectorySlot, strAltnateCodeDirectorySlot, strCMSSignatureSlot)) {
			ZLog::Error(">>> Build CMS signature failed!\n");
			return false;
		}
	}

	uint32_t uCodeDirectorySlotLength = (uint32_t)strCodeDirectorySlot.size();
	uint32_t uRequirementsSlotLength = (uint32_t)strRequirementsSlot.size();
	uint32_t uEntitlementsSlotLength = (uint32_t)strEntitlementsSlot.size();
	uint32_t uDerEntitlementsLength = (uint32_t)strDerEntitlementsSlot.size();
	uint32_t uAltnateCodeDirectorySlotLength = (uint32_t)strAltnateCodeDirectorySlot.size();
	uint32_t uCMSSignatureSlotLength = (uint32_t)strCMSSignatureSlot.size();

	uint32_t uCodeSignBlobCount = 0;
	uCodeSignBlobCount += (uCodeDirectorySlotLength > 0) ? 1 : 0;
	uCodeSignBlobCount += (uRequirementsSlotLength > 0) ? 1 : 0;
	uCodeSignBlobCount += (uEntitlementsSlotLength > 0) ? 1 : 0;
	uCodeSignBlobCount += (uDerEntitlementsLength > 0) ? 1 : 0;
	uCodeSignBlobCount += (uAltnateCodeDirectorySlotLength > 0) ? 1 : 0;
	uCodeSignBlobCount += (uCMSSignatureSlotLength > 0) ? 1 : 0;

	uint32_t uSuperBlobHeaderLength = sizeof(CS_SuperBlob) + uCodeSignBlobCount * sizeof(CS_BlobIndex);
	uint32_t uCodeSignLength = uSuperBlobHeaderLength +
		uCodeDirectorySlotLength +
		uRequirementsSlotLength +
		uEntitlementsSlotLength +
		uDerEntitlementsLength +
		uAltnateCodeDirectorySlotLength +
		uCMSSignatureSlotLength;

	vector<CS_BlobIndex> arrBlobIndexes;
	if (uCodeDirectorySlotLength > 0) {
		CS_BlobIndex blob;
		blob.type = BE((uint32_t)CSSLOT_CODEDIRECTORY);
		blob.offset = BE(uSuperBlobHeaderLength);
		arrBlobIndexes.push_back(blob);
	}

	if (uRequirementsSlotLength > 0) {
		CS_BlobIndex blob;
		blob.type = BE((uint32_t)CSSLOT_REQUIREMENTS);
		blob.offset = BE(uSuperBlobHeaderLength + uCodeDirectorySlotLength);
		arrBlobIndexes.push_back(blob);
	}

	if (uEntitlementsSlotLength > 0) {
		CS_BlobIndex blob;
		blob.type = BE((uint32_t)CSSLOT_ENTITLEMENTS);
		blob.offset = BE(uSuperBlobHeaderLength + uCodeDirectorySlotLength + uRequirementsSlotLength);
		arrBlobIndexes.push_back(blob);
	}

	if (uDerEntitlementsLength > 0) {
		CS_BlobIndex blob;
		blob.type = BE((uint32_t)CSSLOT_DER_ENTITLEMENTS);
		blob.offset = BE(uSuperBlobHeaderLength + uCodeDirectorySlotLength + uRequirementsSlotLength + uEntitlementsSlotLength);
		arrBlobIndexes.push_back(blob);
	}

	if (uAltnateCodeDirectorySlotLength > 0) {
		CS_BlobIndex blob;
		blob.type = BE((uint32_t)CSSLOT_ALTERNATE_CODEDIRECTORIES);
		blob.offset = BE(uSuperBlobHeaderLength + uCodeDirectorySlotLength + uRequirementsSlotLength + uEntitlementsSlotLength + uDerEntitlementsLength);
		arrBlobIndexes.push_back(blob);
	}

	if (uCMSSignatureSlotLength > 0) {
		CS_BlobIndex blob;
		blob.type = BE((uint32_t)CSSLOT_SIGNATURESLOT);
		blob.offset = BE(uSuperBlobHeaderLength + uCodeDirectorySlotLength + uRequirementsSlotLength + uEntitlementsSlotLength + uDerEntitlementsLength + uAltnateCodeDirectorySlotLength);
		arrBlobIndexes.push_back(blob);
	}

	CS_SuperBlob superblob;
	superblob.magic = BE((uint32_t)CSMAGIC_EMBEDDED_SIGNATURE);
	superblob.length = BE(uCodeSignLength);
	superblob.count = BE(uCodeSignBlobCount);

	strOutput.clear();
	strOutput.reserve(uCodeSignLength);
	strOutput.append((const char*)&superblob, sizeof(superblob));
	for (size_t i = 0; i < arrBlobIndexes.size(); i++) {
		CS_BlobIndex& blob = arrBlobIndexes[i];
		strOutput.append((const char*)&blob, sizeof(blob));
	}
	strOutput += strCodeDirectorySlot;
	strOutput += strRequirementsSlot;
	strOutput += strEntitlementsSlot;
	strOutput += strDerEntitlementsSlot;
	strOutput += strAltnateCodeDirectorySlot;
	strOutput += strCMSSignatureSlot;

	if (ZLog::IsDebug()) {
		ZFile::WriteFile("./.zsign_debug/Requirements.slot.new", strRequirementsSlot);
		ZFile::WriteFile("./.zsign_debug/Entitlements.slot.new", strEntitlementsSlot);
		ZFile::WriteFile("./.zsign_debug/Entitlements.der.slot.new", strDerEntitlementsSlot);
		ZFile::WriteFile("./.zsign_debug/Entitlements.plist.new", strEntitlementsSlot.data() + 8, strEntitlementsSlot.size() - 8);
		ZFile::WriteFile("./.zsign_debug/CodeDirectory_SHA1.slot.new", strCodeDirectorySlot);
		ZFile::WriteFile("./.zsign_debug/CodeDirectory_SHA256.slot.new", strAltnateCodeDirectorySlot);
		ZFile::WriteFile("./.zsign_debug/CMSSignature.slot.new", strCMSSignatureSlot);
		ZFile::WriteFile("./.zsign_debug/CMSSignature.der.new", strCMSSignatureSlot.data() + 8, strCMSSignatureSlot.size() - 8);
		ZFile::WriteFile("./.zsign_debug/CodeSignature.blob.new", strOutput);
	}

	return true;
}

bool ZArchO::Sign(ZSignAsset* pSignAsset, 
					bool bForce, 
					const string& strBundleId, 
					const string& strInfoSHA1, 
					const string& strInfoSHA256, 
					const string& strCodeResourcesData)
{
	if (NULL == m_pSignBase) {
		m_bEnoughSpace = false;
		ZLog::Warn(">>> Can't find CodeSignature segment!\n");
		return false;
	}

	string strCodeResourcesSHA1;
	string strCodeResourcesSHA256;
	if (strCodeResourcesData.empty()) {
		strCodeResourcesSHA1.append(20, 0);
		strCodeResourcesSHA256.append(32, 0);
	} else {
		ZSHA::SHA(strCodeResourcesData, strCodeResourcesSHA1, strCodeResourcesSHA256);
	}

	string strCodeSignBlob;
	if (!BuildCodeSignature(pSignAsset, bForce, strBundleId, strInfoSHA1, strInfoSHA256, strCodeResourcesSHA1, strCodeResourcesSHA256, strCodeSignBlob)) {
		ZLog::Error(">>> Build CodeSignature failed!\n");
		return false;
	}

	// FASTSIGN: iOS reads as much as the load command says, which can be less than the file has room for.
	int nSpace = (int)m_uLength - (int)m_uCodeLength;
	if (NULL != m_pCodeSignSegment) {
		nSpace = std::min(nSpace, (int)BO(((codesignature_command*)m_pCodeSignSegment)->datasize));
	}
	if (nSpace < (int)strCodeSignBlob.size()) {
		m_bEnoughSpace = false;
		ZLog::WarnV(">>> No enough CodeSignature space (now: %d, need: %d).\n", nSpace, (int)strCodeSignBlob.size());
		return false;
	}

	memcpy(m_pBase + m_uCodeLength, strCodeSignBlob.data(), strCodeSignBlob.size());
	return true;
}

uint32_t ZArchO::ReallocCodeSignSpace(const string& strNewFile)
{
	ZFile::RemoveFile(strNewFile.c_str());

	uint32_t uNewLength = m_uCodeLength + ZUtil::ByteAlign(((m_uCodeLength / 4096) + 1) * (20 + 32), 4096) + 32768; //32K Should Be Enough
	if (NULL == m_pLinkEditSegment) {
		m_strError = "no __LINKEDIT segment to hold the code signature";   // FASTSIGN
		return 0;
	}
	uNewLength = std::max(uNewLength, m_uLength); // FASTSIGN: there can be room already that the load commands don't mention

	load_command* pseglc = (load_command*)m_pLinkEditSegment;
	switch (BO(pseglc->cmd)) {
	case LC_SEGMENT:
	{
		segment_command* seglc = (segment_command*)m_pLinkEditSegment;
		seglc->vmsize = ZUtil::ByteAlign(std::max(BO(seglc->vmsize) + (uNewLength - m_uLength), uNewLength - BO(seglc->fileoff)), 4096);
		seglc->vmsize = BO(seglc->vmsize);
		seglc->filesize = uNewLength - BO(seglc->fileoff);
		seglc->filesize = BO(seglc->filesize);
	}
	break;
	case LC_SEGMENT_64:
	{
		segment_command_64* seglc = (segment_command_64*)m_pLinkEditSegment;
		seglc->vmsize = ZUtil::ByteAlign(std::max(BO((uint32_t)seglc->vmsize) + (uNewLength - m_uLength), uNewLength - BO((uint32_t)seglc->fileoff)), 4096);
		seglc->vmsize = BO((uint32_t)seglc->vmsize);
		seglc->filesize = uNewLength - BO((uint32_t)seglc->fileoff);
		seglc->filesize = BO((uint32_t)seglc->filesize);
	}
	break;
	}

	codesignature_command* pcslc = (codesignature_command*)m_pCodeSignSegment;
	if (NULL == pcslc) {
		// FASTSIGN: the command is 16 bytes; upstream checked for 4, so 4 to 15 free bytes let it
		// overwrite the start of the code.
		if (m_uLoadCommandsFreeSpace < sizeof(codesignature_command)) {
			m_strError = "no room for the code signature load command (" + std::to_string(m_uLoadCommandsFreeSpace) +
				" bytes free after the load commands, 16 needed)";
			return 0;
		}

		pcslc = (codesignature_command*)(m_pBase + m_uHeaderSize + BO(m_pHeader->sizeofcmds));
		pcslc->cmd = BO(LC_CODE_SIGNATURE);
		pcslc->cmdsize = BO((uint32_t)sizeof(codesignature_command));
		pcslc->dataoff = BO(m_uCodeLength);
		m_pHeader->ncmds = BO(BO(m_pHeader->ncmds) + 1);
		m_pHeader->sizeofcmds = BO(BO(m_pHeader->sizeofcmds) + sizeof(codesignature_command));
	}
	pcslc->datasize = BO(uNewLength - m_uCodeLength);

	if (!ZFile::AppendFile(strNewFile.c_str(), (const char*)m_pBase, m_uLength)) {
		ZFile::RemoveFile(strNewFile.c_str());   // FASTSIGN: no partial file left behind
		return 0;
	}

	string strPadding;
	strPadding.append(uNewLength - m_uLength, 0);
	if (!ZFile::AppendFile(strNewFile.c_str(), strPadding)) {
		ZFile::RemoveFile(strNewFile.c_str());
		return 0;
	}

	return uNewLength;
}

bool ZArchO::InjectDylib(bool bWeakInject, const char* szDylibFile)
{
	if (NULL == m_pHeader) {
		return false;
	}

	uint8_t* pLoadCommand = m_pBase + m_uHeaderSize;
	for (uint32_t i = 0; i < BO(m_pHeader->ncmds); i++) {
		load_command* plc = (load_command*)pLoadCommand;
		uint32_t uLoadType = BO(plc->cmd);
		if (LC_LOAD_DYLIB == uLoadType || LC_LOAD_WEAK_DYLIB == uLoadType) {
			dylib_command* dlc = (dylib_command*)pLoadCommand;
			const char* szDylib = (const char*)(pLoadCommand + BO(dlc->dylib.name.offset));
			if (0 == strcmp(szDylib, szDylibFile)) {
				if ((bWeakInject && (LC_LOAD_WEAK_DYLIB != uLoadType)) || (!bWeakInject && (LC_LOAD_DYLIB != uLoadType))) {
					dlc->cmd = BO((uint32_t)(bWeakInject ? LC_LOAD_WEAK_DYLIB : LC_LOAD_DYLIB));
					const char* oldLoadType = bWeakInject ? "LC_LOAD_DYLIB" : "LC_LOAD_WEAK_DYLIB";
					const char* newLoadType = bWeakInject ? "LC_LOAD_WEAK_DYLIB" : "LC_LOAD_DYLIB";
					ZLog::WarnV(">>>\t\t %s -> %s\n", oldLoadType, newLoadType);
				}
				return true;
			}
		}
		pLoadCommand += BO(plc->cmdsize);
	}

	uint32_t uDylibFileLength = (uint32_t)strlen(szDylibFile);
	uint32_t uDylibFilePadding = (8 - uDylibFileLength % 8);
	uint32_t uDylibCommandSize = sizeof(dylib_command) + uDylibFileLength + uDylibFilePadding;
	if (m_uLoadCommandsFreeSpace > 0 && m_uLoadCommandsFreeSpace < uDylibCommandSize) { // some bin doesn't have '__text'
		ZLog::Error(">>> Can't find free space of LoadCommands for LC_LOAD_DYLIB or LC_LOAD_WEAK_DYLIB!\n");
		return false;
	}

	//add
	dylib_command* dlc = (dylib_command*)(m_pBase + m_uHeaderSize + BO(m_pHeader->sizeofcmds));
	dlc->cmd = BO((uint32_t)(bWeakInject ? LC_LOAD_WEAK_DYLIB : LC_LOAD_DYLIB));
	dlc->cmdsize = BO(uDylibCommandSize);
	dlc->dylib.name.offset = BO((uint32_t)sizeof(dylib_command));
	dlc->dylib.timestamp = BO((uint32_t)2);
	dlc->dylib.current_version = 0;
	dlc->dylib.compatibility_version = 0;

	string strDylibFile = szDylibFile;
	strDylibFile.append(uDylibFilePadding, 0);

	uint8_t* pDylibFile = (uint8_t*)dlc + sizeof(dylib_command);
	memcpy(pDylibFile, strDylibFile.data(), strDylibFile.size());

	m_pHeader->ncmds = BO(BO(m_pHeader->ncmds) + 1);
	m_pHeader->sizeofcmds = BO(BO(m_pHeader->sizeofcmds) + uDylibCommandSize);

	return true;
}

void ZArchO::RemoveDylibs(const set<string>& setDylibs)
{
	uint8_t* pLoadCommand = m_pBase + m_uHeaderSize;
	uint32_t old_load_command_size = m_pHeader->sizeofcmds;
	uint8_t* new_load_command_data = (uint8_t*)malloc(old_load_command_size);
	if (NULL == new_load_command_data) {
		return;
	}

	memset(new_load_command_data, 0, old_load_command_size);
	uint32_t new_load_command_size = 0;
	uint32_t clear_num = 0;
	uint32_t clear_data_size = 0;
	for (uint32_t i = 0; i < BO(m_pHeader->ncmds); i++) {
		load_command* plc = (load_command*)pLoadCommand;
		uint32_t load_command_size = BO(plc->cmdsize);
		if (LC_LOAD_DYLIB == BO(plc->cmd) || LC_LOAD_WEAK_DYLIB == BO(plc->cmd)) {
			dylib_command* dlc = (dylib_command*)pLoadCommand;
			const char* szDylib = (const char*)(pLoadCommand + BO(dlc->dylib.name.offset));
			string dylibName = szDylib;
			if (setDylibs.count(dylibName) > 0) {
				ZLog::PrintV("\t\t\t%s\tclear\n", szDylib);
				clear_num++;
				clear_data_size += load_command_size;
				pLoadCommand += BO(plc->cmdsize);
				continue;
			}
			ZLog::PrintV("\t\t\t%s\n", szDylib);
		}
		new_load_command_size += load_command_size;
		memcpy(new_load_command_data, pLoadCommand, load_command_size);
		new_load_command_data += load_command_size;
		pLoadCommand += BO(plc->cmdsize);
	}
	pLoadCommand -= m_pHeader->sizeofcmds;

	m_pHeader->ncmds = BO(BO(m_pHeader->ncmds) - clear_num);
	m_pHeader->sizeofcmds = BO(BO(m_pHeader->sizeofcmds) - clear_data_size);
	new_load_command_data -= new_load_command_size;
	memset(pLoadCommand, 0, old_load_command_size);
	memcpy(pLoadCommand, new_load_command_data, new_load_command_size);
	free(new_load_command_data);
}
