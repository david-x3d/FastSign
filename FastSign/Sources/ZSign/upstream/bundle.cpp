#include "bundle.h"
#include "common.h"
#include "macho.h"
#include "sys/stat.h"
#include "sys/types.h"
// FASTSIGN (B23 stage 1): CodeResources file hashes on a small pool.
#include <atomic>
#include <deque>
#include <thread>

ZBundle::ZBundle()
{
	m_pSignAssets = NULL;
	m_pSignAsset = NULL;
	m_bForceSign = false;
	m_bWeakInject = false;
	m_bRemoveProvision = false;
	m_bEnableDocuments = false;
	m_bRemoveExtensions = false;
	m_bRemoveWatchApp = false;
	m_bRemoveUISupportedDevices = false;
	m_bInjectExtensions = false;
	m_bStrict = false;
}

bool ZBundle::FindAppFolder(const string& strFolder, string& strAppFolder)
{
	if (ZFile::IsPathSuffix(strFolder, ".app") || ZFile::IsPathSuffix(strFolder, ".appex")) {
		strAppFolder = strFolder;
		return true;
	}

	ZFile::EnumFolder(strFolder.c_str(), true, [&](bool bFolder, const string& strPath) {
		string strName = ZUtil::GetBaseName(strPath.c_str());
		if ("__MACOSX" == strName) {
			return true;
		}
		return false;
	}, [&](bool bFolder, const string& strPath) {
		if (bFolder) {
			if (ZFile::IsPathSuffix(strPath, ".app") || ZFile::IsPathSuffix(strPath, ".appex")) {
				strAppFolder = strPath;
				return true;
			}
		}
		return false;
	});

	return (!strAppFolder.empty());
}

bool ZBundle::GetSignFolderInfo(const string& strFolder, jvalue& jvNode, bool bGetName)
{
	string strInfoPlistData;
	string strInfoPlistPath = strFolder + "/Info.plist";
	ZFile::ReadFile(strInfoPlistPath.c_str(), strInfoPlistData);

	jvalue jvInfo;
	jvInfo.read_plist(strInfoPlistData);
	string strBundleId = jvInfo["CFBundleIdentifier"];
	string strBundleExe = jvInfo["CFBundleExecutable"];
	string strBundleVersion = jvInfo["CFBundleVersion"];
	if (strBundleId.empty() || strBundleExe.empty()) {
		return false;
	}

	string strInfoSHA1;
	string strInfoSHA256;
	ZSHA::SHABase64(strInfoPlistData, strInfoSHA1, strInfoSHA256);

	jvNode["bundle_id"] = strBundleId;
	jvNode["bundle_version"] = strBundleVersion;
	jvNode["bundle_executable"] = strBundleExe;
	jvNode["sha1"] = strInfoSHA1;
	jvNode["sha256"] = strInfoSHA256;
	if (!jvNode.has("path")) {
		jvNode["path"] = strFolder.substr(m_strAppFolder.size() + 1);
	}

	if (bGetName) {
		string strBundleName = jvInfo["CFBundleDisplayName"];
		if (strBundleName.empty()) {
			strBundleName = jvInfo["CFBundleName"].as_cstr();
		}
		jvNode["name"] = strBundleName;
	}

	return true;
}

static bool IsSymlink(const string& strPath)
{
	struct stat st = { 0 };
	return 0 == lstat(strPath.c_str(), &st) && S_ISLNK(st.st_mode);
}

static string PathBaseName(const string& strPath)
{
	size_t nPos = strPath.find_last_of('/');
	return nPos == string::npos ? strPath : strPath.substr(nPos + 1);
}

static bool IsDSYMComponent(const string& strName)
{
	if (strName.size() < 5) {
		return false;
	}
	size_t n = strName.size() - 5;
	return strName[n] == '.' &&
		(strName[n + 1] == 'd' || strName[n + 1] == 'D') &&
		(strName[n + 2] == 's' || strName[n + 2] == 'S') &&
		(strName[n + 3] == 'y' || strName[n + 3] == 'Y') &&
		(strName[n + 4] == 'm' || strName[n + 4] == 'M');
}

// FASTSIGN (B43): skip debug-symbol folders by whole path component, never a file whose name merely
// contains ".dSYM"; BundleHygiene removes these folders before the app signs, the raw signer matches it.
static bool IsInDSYMFolder(const string& strFolder, const string& strPath, bool bFolder)
{
	string strRel = strPath;
	size_t nPrefix = strFolder.size();
	if (strRel.size() > nPrefix && 0 == strRel.compare(0, nPrefix, strFolder) && strRel[nPrefix] == '/') {
		strRel = strRel.substr(nPrefix + 1);
	}
	size_t nStart = 0;
	while (nStart <= strRel.size()) {
		size_t nSlash = strRel.find('/', nStart);
		bool bLast = (nSlash == string::npos);
		string strComp = strRel.substr(nStart, bLast ? string::npos : nSlash - nStart);
		if (!strComp.empty() && (!bLast || bFolder) && IsDSYMComponent(strComp)) {
			return true;
		}
		if (bLast) {
			break;
		}
		nStart = nSlash + 1;
	}
	return false;
}

// FASTSIGN (B43): Apple/stock zsign omit these exact names from files2 at any depth for .DS_Store and
// locversion.plist, and only at the bundle root for Info.plist and PkgInfo. Links follow the same rules.
static bool IsOmittedResource(const string& strKey)
{
	if ("Info.plist" == strKey || "PkgInfo" == strKey || ".DS_Store" == PathBaseName(strKey)) {
		return true;
	}
	return ZFile::IsPathSuffix(strKey, ".lproj/locversion.plist");
}

// FASTSIGN (B43): resolve a bundle executable that is a symlink to a regular file inside the same bundle.
// Follows relative links only, never leaves the bundle, and returns the final relative target path.
static bool ResolveBundleExecutable(const string& strBaseFolder, const string& strBundleExe, string& strRel, string& strError)
{
	string strExe = strBundleExe;
	ZUtil::StringReplace(strExe, "\\", "/");
	if (strExe.empty()) {
		strError = "the executable name is empty";
		return false;
	}
	if (strExe[0] == '/') {
		strError = "the executable path is absolute: " + strBundleExe;
		return false;
	}
	deque<string> dqPending;
	size_t nStart = 0;
	while (nStart <= strExe.size()) {
		size_t nSlash = strExe.find('/', nStart);
		string strPart = strExe.substr(nStart, nSlash == string::npos ? string::npos : nSlash - nStart);
		if (!strPart.empty()) {
			dqPending.push_back(strPart);
		}
		if (nSlash == string::npos) {
			break;
		}
		nStart = nSlash + 1;
	}
	vector<string> arrDone;
	int nHops = 0;
	while (!dqPending.empty()) {
		string strPart = dqPending.front();
		dqPending.pop_front();
		if ("." == strPart) {
			continue;
		}
		if (".." == strPart) {
			if (arrDone.empty()) {
				strError = "the executable points outside its bundle: " + strBundleExe;
				return false;
			}
			arrDone.pop_back();
			continue;
		}
		arrDone.push_back(strPart);
		string strCurrent;
		for (size_t i = 0; i < arrDone.size(); i++) {
			if (i) {
				strCurrent += "/";
			}
			strCurrent += arrDone[i];
		}
		string strPath = strBaseFolder + "/" + strCurrent;
		struct stat st = { 0 };
		if (0 != lstat(strPath.c_str(), &st)) {
			strError = "the executable doesn't exist: " + strCurrent;
			return false;
		}
		if (S_ISLNK(st.st_mode)) {
			if (++nHops > 40) {
				strError = "the executable link chain is too deep: " + strBundleExe;
				return false;
			}
			char szTarget[PATH_MAX + 1] = { 0 };
			ssize_t n = readlink(strPath.c_str(), szTarget, PATH_MAX);
			if (n <= 0) {
				strError = "can't read the executable symlink: " + strCurrent;
				return false;
			}
			string strTarget(szTarget, (size_t)n);
			ZUtil::StringReplace(strTarget, "\\", "/");
			if (!strTarget.empty() && strTarget[0] == '/') {
				strError = "the executable points outside its bundle: " + strCurrent;
				return false;
			}
			arrDone.pop_back();
			vector<string> arrTarget;
			size_t nPos = 0;
			while (nPos <= strTarget.size()) {
				size_t nNext = strTarget.find('/', nPos);
				string strNext = strTarget.substr(nPos, nNext == string::npos ? string::npos : nNext - nPos);
				if (!strNext.empty()) {
					arrTarget.push_back(strNext);
				}
				if (nNext == string::npos) {
					break;
				}
				nPos = nNext + 1;
			}
			for (size_t i = arrTarget.size(); i > 0; i--) {
				dqPending.push_front(arrTarget[i - 1]);
			}
			continue;
		}
		if (!dqPending.empty() && !S_ISDIR(st.st_mode)) {
			strError = "the executable path isn't a folder: " + strCurrent;
			return false;
		}
		if (dqPending.empty() && !S_ISREG(st.st_mode)) {
			strError = "the executable isn't a regular file: " + strCurrent;
			return false;
		}
	}
	if (arrDone.empty()) {
		strError = "the executable has no target: " + strBundleExe;
		return false;
	}
	strRel.clear();
	for (size_t i = 0; i < arrDone.size(); i++) {
		if (i) {
			strRel += "/";
		}
		strRel += arrDone[i];
	}
	return true;
}

// FASTSIGN (B36): which folders are code bundles. .xpc services and plug-in .bundles that name an executable
// get their own seal like .app, .appex and .framework (upstream left them unsealed).
static bool IsBundleSuffix(const string& strPath)
{
	return ZFile::IsPathSuffix(strPath, ".app") || ZFile::IsPathSuffix(strPath, ".appex") ||
		ZFile::IsPathSuffix(strPath, ".framework") || ZFile::IsPathSuffix(strPath, ".xctest") ||
		ZFile::IsPathSuffix(strPath, ".xpc");
}

bool ZBundle::GetObjectsToSign(const string& strFolder, jvalue& jvInfo)
{
	vector<string> allBundles;
	bool bBad = false;
	
	std::function<void(const string&)> findAllBundles = [&](const string& currentPath) {
		ZFile::EnumFolder(currentPath.c_str(), false, NULL, [&](bool bFolder, const string& strPath) {
			if (bFolder) {
				bool bBundle = IsBundleSuffix(strPath);
				if (!bBundle && ZFile::IsPathSuffix(strPath, ".bundle")) {
					jvalue jvPlist;
					jvPlist.read_plist_from_file("%s/Info.plist", strPath.c_str());
					// FASTSIGN (B43): a .bundle is code only when CFBundleExecutable names an existing regular
					// Mach-O file. Otherwise it is resources sealed by its parent: never removed or signed alone.
					string strExe = jvPlist["CFBundleExecutable"].as_string();
					if (!strExe.empty()) {
						string strExePath = strPath + "/" + strExe;
						struct stat st = { 0 };
						bBundle = 0 == stat(strExePath.c_str(), &st) && S_ISREG(st.st_mode) &&
							ZMachO::KIND_NONE != ZMachO::ProbeFile(strExePath.c_str());
					}
				}
				if (bBundle) {
					allBundles.push_back(strPath);
				}
				findAllBundles(strPath);
			}
			return false;
		});
	};
	
	findAllBundles(strFolder);
	
	sort(allBundles.begin(), allBundles.end(), [](const string& a, const string& b) {
		size_t depthA = count(a.begin(), a.end(), '/');
		size_t depthB = count(b.begin(), b.end(), '/');
		// deeper paths first
		return depthA > depthB;
	});
	
	for (const string& bundlePath : allBundles) {
		jvalue jvNode;
		if (GetSignFolderInfo(bundlePath, jvNode)) {
			jvInfo["folders"].push_back(jvNode);
			continue;
		}
		// FASTSIGN (B36): upstream dropped these silently and the bundle shipped without a seal. iOS refuses to
		// install a framework or extension it can't read, so say which one and why.
		jvalue jvPlist;
		bool bHasPlist = ZFile::IsFileExistsV("%s/Info.plist", bundlePath.c_str());
		if (bHasPlist) {
			jvPlist.read_plist_from_file("%s/Info.plist", bundlePath.c_str());
		}
		bool bFramework = ZFile::IsPathSuffix(bundlePath, ".framework");
		if (bFramework && bHasPlist && jvPlist["CFBundleExecutable"].as_string().empty() && !jvPlist["CFBundleIdentifier"].as_string().empty()) {
			continue; // resource-only framework: nothing to sign, sealed by its parent
		}
		const char* why = !bHasPlist ? "has no Info.plist at its root (iOS needs a flat bundle)" :
			jvPlist["CFBundleIdentifier"].as_string().empty() ? "has no CFBundleIdentifier in its Info.plist" :
			"has no CFBundleExecutable in its Info.plist";
		if (m_bStrict) {
			ZLog::ErrorV(">>> Can't sign, this bundle %s: %s\n", why, bundlePath.c_str());
			bBad = true;
			break;
		}
		ZLog::WarnV(">>> Not sealed, this bundle %s: %s\n", why, bundlePath.c_str());
	}
	if (bBad) {
		return false;
	}
	
	ZFile::EnumFolder(strFolder.c_str(), true, NULL, [&](bool bFolder, const string& strPath) {
		if (bFolder || IsInDSYMFolder(strFolder, strPath, bFolder)) {
			return false;
		}
		// FASTSIGN (B27): a symlink is sealed as a link; the file it points to is signed in its own right.
		if (IsSymlink(strPath)) {
			return false;
		}
		// FASTSIGN (B29, B36): a bounds-checked probe instead of the bare magic test. Broken fat headers
		// (Java classes) are resources; FAT_MAGIC_64 is listed so signing refuses it by name.
		bool bMachO = (ZMachO::KIND_NONE != ZMachO::ProbeFile(strPath.c_str()));
		if (bMachO) {
			jvInfo["files"].push_back(strPath.substr(m_strAppFolder.size() + 1));
		}
		return false;
	});

	return true;
}

bool ZBundle::GenerateCodeResources(const string& strFolder, jvalue& jvCodeRes)
{
	set<string> setFiles;
	map<string, string> mapLinks; // FASTSIGN (B27): sealed as {symlink: target} in files2, left out of files
	ZFile::EnumFolder(strFolder.c_str(), true, NULL, [&](bool bFolder, const string& strPath) {
		if (!bFolder) {
			string strNode = strPath.substr(strFolder.size() + 1);
			ZUtil::StringReplace(strNode, "\\", "/");
			if (IsSymlink(strPath)) {
				char szTarget[PATH_MAX + 1] = { 0 };
				ssize_t n = readlink(strPath.c_str(), szTarget, PATH_MAX);
				mapLinks[strNode] = (n > 0) ? string(szTarget, (size_t)n) : string();
				return false;
			}
			setFiles.insert(strNode);
		}
		return false;
	});

	jvalue jvInfo;
	jvInfo.read_plist_from_file("%s/Info.plist", strFolder.c_str());
	string strBundleExe = jvInfo["CFBundleExecutable"];

#ifdef _WIN32
	iconv ic;
	strBundleExe = ic.U82A(strBundleExe);
#endif

	string strExeRel = strBundleExe;
	string strExeError;
	// FASTSIGN (B43): an executable symlink is signed at its in-bundle target, which is excluded from
	// resource hashes; the link itself stays in mapLinks and is sealed as a symlink.
	if (!ResolveBundleExecutable(strFolder, strBundleExe, strExeRel, strExeError)) {
		ZLog::ErrorV(">>> Can't seal the bundle, %s: %s\n", strExeError.c_str(), strFolder.c_str());
		return false;
	}
	setFiles.erase("_CodeSignature/CodeResources");
	setFiles.erase(strBundleExe);
	setFiles.erase(strExeRel);
	
	jvCodeRes.clear();
	jvCodeRes["files"] = jvalue(jvalue::E_OBJECT);
	jvCodeRes["files2"] = jvalue(jvalue::E_OBJECT);

	// FASTSIGN (B23 stage 1): hash every file on up to 4 threads first (no logging, each thread writes only its
	// own slots), then build the plist serially in set order, so the output is byte-identical to a serial run.
	// 4 is the audit's cap: more threads raised peak memory (fallguys 132 to 217 MB at 6) for little gain.
	vector<string> arrKeys(setFiles.begin(), setFiles.end());
	vector<string> arrSHA1(arrKeys.size()), arrSHA256(arrKeys.size());
	vector<char> arrOK(arrKeys.size(), 0);
	{
		const size_t kMaxThreads = 4;
		size_t nThreads = arrKeys.size() < kMaxThreads ? arrKeys.size() : kMaxThreads;
		std::atomic<size_t> next(0);
		auto worker = [&]() {
			for (size_t i; (i = next.fetch_add(1)) < arrKeys.size();) {
				if (m_bRemoveProvision && arrKeys[i] == "embedded.mobileprovision") continue;
				arrOK[i] = ZSHA::SHABase64File((strFolder + "/" + arrKeys[i]).c_str(), arrSHA1[i], arrSHA256[i]) ? 1 : 0;
			}
		};
		vector<std::thread> arrThreads;
		for (size_t t = 1; t < nThreads; t++) arrThreads.emplace_back(worker);
		worker();
		for (auto& t : arrThreads) t.join();
	}
	size_t uIndex = 0;
	for (string strKey : setFiles) {
		size_t uMine = uIndex++;
		if (m_bRemoveProvision && strKey == "embedded.mobileprovision") {
			string strProvFile = strFolder + "/embedded.mobileprovision";
			remove(strProvFile.c_str());
			ZLog::Print(">>> Removed embedded.mobileprovision\n");
			continue;
		}

		string strFile = strFolder + "/" + strKey;
		string strSHA1Base64;
		string strSHA256Base64;
		strSHA1Base64 = arrSHA1[uMine];
		strSHA256Base64 = arrSHA256[uMine];
		if (!arrOK[uMine]) {
			ZLog::ErrorV(">>> Can't get file SHASum! %s\n", strFile.c_str());
			return false;
		}

#ifdef _WIN32
		strKey = ic.A2U8(strKey);
#endif

		bool bomit1 = false;
		bool bomit2 = false;

		if (ZFile::IsPathSuffix(strKey, ".lproj/locversion.plist")) {
			bomit1 = true;
			bomit2 = true;
		}

		// FASTSIGN (B43): exact basename for .DS_Store, not any name merely ending in it.
		if (".DS_Store" == PathBaseName(strKey) || "Info.plist" == strKey || "PkgInfo" == strKey) {
			bomit2 = true;
		}

		if (!bomit1) {
			if (string::npos != strKey.rfind(".lproj/")) {
				jvCodeRes["files"][strKey]["hash"] = "data:" + strSHA1Base64;
				jvCodeRes["files"][strKey]["optional"] = true;
			} else {
				jvCodeRes["files"][strKey] = "data:" + strSHA1Base64;
			}
		}

		if (!bomit2) {
			jvCodeRes["files2"][strKey]["hash"] = "data:" + strSHA1Base64;
			jvCodeRes["files2"][strKey]["hash2"] = "data:" + strSHA256Base64;
			if (string::npos != strKey.rfind(".lproj/")) {
				jvCodeRes["files2"][strKey]["optional"] = true;
			}
		}
	}

	for (map<string, string>::const_iterator it = mapLinks.begin(); it != mapLinks.end(); ++it) {
		// FASTSIGN (B43): omitted names are left out of files2 as links too (a PkgInfo symlink, say).
		if (IsOmittedResource(it->first)) {
			continue;
		}
		if (it->second.empty()) {
			ZLog::ErrorV(">>> Can't read the symlink: %s/%s\n", strFolder.c_str(), it->first.c_str());
			return false;
		}
		jvCodeRes["files2"][it->first]["symlink"] = it->second;
	}

	jvCodeRes["rules"]["^.*"] = true;
	jvCodeRes["rules"]["^.*\\.lproj/"]["optional"] = true;
	jvCodeRes["rules"]["^.*\\.lproj/"]["weight"] = 1000.0;
	jvCodeRes["rules"]["^.*\\.lproj/locversion.plist$"]["omit"] = true;
	jvCodeRes["rules"]["^.*\\.lproj/locversion.plist$"]["weight"] = 1100.0;
	jvCodeRes["rules"]["^Base\\.lproj/"]["weight"] = 1010.0;
	jvCodeRes["rules"]["^version.plist$"] = true;

	jvCodeRes["rules2"]["^.*"] = true;
	jvCodeRes["rules2"][".*\\.dSYM($|/)"]["weight"] = 11.0;
	jvCodeRes["rules2"]["^(.*/)?\\.DS_Store$"]["omit"] = true;
	jvCodeRes["rules2"]["^(.*/)?\\.DS_Store$"]["weight"] = 2000.0;
	jvCodeRes["rules2"]["^.*\\.lproj/"]["optional"] = true;
	jvCodeRes["rules2"]["^.*\\.lproj/"]["weight"] = 1000.0;
	jvCodeRes["rules2"]["^.*\\.lproj/locversion.plist$"]["omit"] = true;
	jvCodeRes["rules2"]["^.*\\.lproj/locversion.plist$"]["weight"] = 1100.0;
	jvCodeRes["rules2"]["^Base\\.lproj/"]["weight"] = 1010.0;
	jvCodeRes["rules2"]["^Info\\.plist$"]["omit"] = true;
	jvCodeRes["rules2"]["^Info\\.plist$"]["weight"] = 20.0;
	jvCodeRes["rules2"]["^PkgInfo$"]["omit"] = true;
	jvCodeRes["rules2"]["^PkgInfo$"]["weight"] = 20.0;
	jvCodeRes["rules2"]["^embedded\\.provisionprofile$"]["weight"] = 20.0;
	jvCodeRes["rules2"]["^version\\.plist$"]["weight"] = 20.0;

	return true;
}

void ZBundle::GetChangedFiles(jvalue& jvNode, vector<string>& arrChangedFiles)
{
	if (jvNode.has("files")) {
		for (size_t i = 0; i < jvNode["files"].size(); i++) {
			arrChangedFiles.push_back(jvNode["files"][i]);
		}
	}

	if (jvNode.has("folders")) {
		for (size_t i = 0; i < jvNode["folders"].size(); i++) {
			jvalue& jvSubNode = jvNode["folders"][i];
			GetChangedFiles(jvSubNode, arrChangedFiles);
			string strPath = jvSubNode["path"];
			arrChangedFiles.push_back(strPath + "/_CodeSignature/CodeResources");
			arrChangedFiles.push_back(strPath + "/" + jvSubNode["bundle_executable"].as_string());
		}
	}
}

void ZBundle::GetNodeChangedFiles(jvalue& jvNode)
{
	if (jvNode.has("folders")) {
		for (size_t i = 0; i < jvNode["folders"].size(); i++) {
			GetNodeChangedFiles(jvNode["folders"][i]);
		}
	}

	vector<string> arrChangedFiles;
	GetChangedFiles(jvNode, arrChangedFiles);
	for (size_t i = 0; i < arrChangedFiles.size(); i++) {
		jvNode["changed"].push_back(arrChangedFiles[i]);
	}

	if ("/" == jvNode["path"]) { // root
		jvNode["changed"].push_back("embedded.mobileprovision");
	}
}

static bool IsAppExtensionPath(const string& strPath)
{
	// Top-level app extension: PlugIns/<name>.appex or Extensions/<name>.appex.
	// Restrict to a single path component under PlugIns/Extensions so watch-app
	// and other nested .appex bundles (different arch/container) are left alone.
	if (!ZFile::IsPathSuffix(strPath, ".appex")) {
		return false;
	}
	if (1 != count(strPath.begin(), strPath.end(), '/')) {
		return false;
	}
	return (0 == strPath.rfind("PlugIns/", 0) || 0 == strPath.rfind("Extensions/", 0));
}

bool ZBundle::SignNode(jvalue& jvNode)
{
	if (jvNode.has("files")) {
		for (size_t i = 0; i < jvNode["files"].size(); i++) {
			string strFile = jvNode["files"][i];
			ZLog::PrintV(">>> SignFile: \t%s\n", strFile.c_str());
			ZMachO macho;
			if (macho.InitV("%s/%s", m_strAppFolder.c_str(), strFile.c_str())) {
				// FASTSIGN (B41): loose code gets no entitlements unless the plan names this file. Bundle
				// executables are listed here too and are signed again with their bundle's entitlements below.
				ZSignAsset assetLoose = *m_pSignAsset;
				map<string, string>::const_iterator itLoose = m_mapEntitlements.find(strFile);
				assetLoose.m_strEntitleData = (itLoose != m_mapEntitlements.end()) ? itLoose->second : "";
				if (!macho.Sign(&assetLoose, m_bForceSign, "", "", "", "")) {
					// FASTSIGN (B40): reason first, path last.
					ZLog::ErrorV(">>> Can't sign, %s: %s/%s\n", macho.m_strError.c_str(), m_strAppFolder.c_str(), strFile.c_str());
					return false;
				}
			} else if (m_bStrict) {
				ZLog::ErrorV(">>> Can't sign, %s: %s/%s\n", macho.m_strError.c_str(), m_strAppFolder.c_str(), strFile.c_str());
				return false;
			} else {
				ZLog::WarnV(">>> Warning: Skipping non-Mach-O file: \t%s\n", strFile.c_str());
			}
		}
	}
	
	if (jvNode.has("folders")) {
		for (size_t i = 0; i < jvNode["folders"].size(); i++) {
			if (!SignNode(jvNode["folders"][i])) {
				return false;
			}
		}
	}

	jbase64 b64;
	string strInfoSHA1;
	string strInfoSHA256;
	string strFolder = jvNode["path"];
	string strBundleId = jvNode["bundle_id"];
	string strBundleExe = jvNode["bundle_executable"];
	b64.decode(jvNode["sha1"].as_cstr(), strInfoSHA1);
	b64.decode(jvNode["sha256"].as_cstr(), strInfoSHA256);
	if (strBundleId.empty() || strBundleExe.empty() || strInfoSHA1.empty() ||
		strInfoSHA256.empty()) {
		ZLog::ErrorV(">>> Can't get BundleID or BundleExecute or Info.plist SHASum in Info.plist! %s\n", strFolder.c_str());
		return false;
	}

#ifdef _WIN32
	iconv ic;
	strBundleExe = ic.U82A(strBundleExe);
#endif

	string strBaseFolder = m_strAppFolder;
	if ("/" != strFolder) {
		strBaseFolder += "/";
		strBaseFolder += strFolder;
	}

	string strExeRel = strBundleExe;
	string strExeError;
	// FASTSIGN (B43): resolve an executable symlink once to its safe in-bundle target, then sign that file.
	if (!ResolveBundleExecutable(strBaseFolder, strBundleExe, strExeRel, strExeError)) {
		ZLog::ErrorV(">>> Can't sign the bundle executable, %s: %s (%s)\n", strExeError.c_str(), strBundleExe.c_str(), strBaseFolder.c_str());
		return false;
	}
	string strExePath = strBaseFolder + "/" + strExeRel;
	ZLog::PrintV(">>> SignFolder: %s, (%s)\n", ("/" == strFolder) ? ZUtil::GetBaseName(m_strAppFolder.c_str()) : strFolder.c_str(), strBundleExe.c_str());

	ZMachO macho;
	if (!macho.Init(strExePath.c_str())) {
		ZLog::ErrorV(">>> Can't sign the bundle executable, %s: %s\n", macho.m_strError.c_str(), strExePath.c_str());
		return false;
	}

	bool bForceSign = m_bForceSign;
	if ("/" == strFolder) { // inject/remove dylib before CodeResources generation
		for (const string& strDylibFile : m_arrInjectDylibs) {
			if (macho.InjectDylib(m_bWeakInject, strDylibFile.c_str())) {
				bForceSign = true;
			}
		}
		if (!m_setRemoveDylibs.empty()) {
			macho.RemoveDylibs(m_setRemoveDylibs);
			for (const string& name : m_setRemoveDylibs) {
				string baseName = name;
				if (baseName.find("@executable_path/") == 0) {
					baseName = baseName.substr(17);
				}
				ZFile::RemoveFileV("%s/%s", m_strAppFolder.c_str(), baseName.c_str());
			}
			bForceSign = true;
		}
	} else if (m_bInjectExtensions && !m_arrInjectDylibNames.empty() && IsAppExtensionPath(strFolder)) {
		// App extensions run as separate processes and don't inherit the main
		// app's injected dylibs, so inject them here too. The dylibs stay as a
		// single shared copy at the app root, referenced from the extension
		// executable via a relative path back up to it.
		string strPrefix;
		for (size_t i = 0, n = 1 + (size_t)count(strFolder.begin(), strFolder.end(), '/'); i < n; i++) {
			strPrefix += "../";
		}
		for (const string& strName : m_arrInjectDylibNames) {
			string strLoadPath = "@executable_path/" + strPrefix + strName;
			if (macho.InjectDylib(m_bWeakInject, strLoadPath.c_str())) {
				bForceSign = true;
			}
		}
	}

	// The matched profile must land in the bundle BEFORE CodeResources is
	// generated: the seal hashes every file in the bundle, so a profile
	// written after sealing leaves the bundle failing Apple's verifier with
	// "a sealed resource is missing or invalid" (codesign --verify --strict).
	if (m_pSignAssets) {
		auto endsWith = [](const string& str, const string& suffix) {
			return str.size() >= suffix.size() && 0 == str.compare(str.size()-suffix.size(), suffix.size(), suffix);
		};
		for (auto it = m_pSignAssets->rbegin(); it != m_pSignAssets->rend(); ++it) {
			m_pSignAsset = &(*it);
			if (endsWith(m_pSignAsset->m_strApplicationId, strBundleId)) {
				if (!ZFile::WriteFileV(m_pSignAsset->m_strProvData, "%s/%s/embedded.mobileprovision", m_strAppFolder.c_str(), strFolder.c_str())) {
					ZLog::ErrorV(">>> Can't write embedded.mobileprovision!\n");
					return false;
				}
				bForceSign = true;
				break;
			}
		}
	}

	ZFile::CreateFolderV("%s/_CodeSignature", strBaseFolder.c_str());
	string strCodeResFile = strBaseFolder + "/_CodeSignature/CodeResources";

	jvalue jvCodeRes;
	if (!bForceSign) {
		jvCodeRes.read_plist_from_file(strCodeResFile.c_str());
	}

	if (bForceSign || jvCodeRes.is_null()) { // create
		if (!GenerateCodeResources(strBaseFolder, jvCodeRes)) {
			ZLog::ErrorV(">>> Create CodeResources failed! %s\n", strBaseFolder.c_str());
			return false;
		}
	} else if (jvNode.has("changed")) { // use existsed
		for (size_t i = 0; i < jvNode["changed"].size(); i++) {
			string strFile = jvNode["changed"][i].as_cstr();
			string strRealFile = m_strAppFolder + "/" + strFile;

			string strFileSHA1;
			string strFileSHA256;
			if (!ZSHA::SHABase64File(strRealFile.c_str(), strFileSHA1, strFileSHA256)) {
				ZLog::ErrorV(">>> Can't get changed file SHASum! %s", strFile.c_str());
				return false;
			}

			string strKey = strFile;
			if ("/" != strFolder) {
				strKey = strFile.substr(strFolder.size() + 1);
			}

			jvCodeRes["files"][strKey] = "data:" + strFileSHA1;
			jvCodeRes["files2"][strKey]["hash"] = "data:" + strFileSHA1;
			jvCodeRes["files2"][strKey]["hash2"] = "data:" + strFileSHA256;

			ZLog::DebugV("\t\tChanged file: %s, %s\n", strFileSHA1.c_str(), strKey.c_str());
		}
	}

	string strCodeResData;
	jvCodeRes.style_write_plist(strCodeResData);
	if (!ZFile::WriteFile(strCodeResFile.c_str(), strCodeResData)) {
		ZLog::ErrorV("\tWriting CodeResources failed! %s\n", strCodeResFile.c_str());
		return false;
	}

	// FASTSIGN: per-bundle entitlements.
	ZSignAsset* pAsset = m_pSignAsset;
	ZSignAsset assetOverride;
	map<string, string>::const_iterator itEnt = m_mapEntitlements.find(strFolder);
	if (itEnt != m_mapEntitlements.end()) {
		assetOverride = *m_pSignAsset;
		assetOverride.m_strEntitleData = itEnt->second;
		pAsset = &assetOverride;
		ZLog::PrintV(">>> Entitlements: \t%s (per bundle)\n", strFolder.c_str());
	} else if (!m_mapEntitlements.empty()) {
		// FASTSIGN (B41): with a plan, a bundle it doesn't name (an XPC service, a plug-in .bundle) gets no
		// entitlements rather than the profile's full set.
		assetOverride = *m_pSignAsset;
		assetOverride.m_strEntitleData = "";
		pAsset = &assetOverride;
		ZLog::PrintV(">>> Entitlements: \t%s (none, not in the plan)\n", strFolder.c_str());
	}

	if (!macho.Sign(pAsset, bForceSign, strBundleId, strInfoSHA1, strInfoSHA256, strCodeResData)) {
		ZLog::ErrorV(">>> Can't sign, %s: %s\n", macho.m_strError.c_str(), strExePath.c_str());
		return false;
	}

	return true;
}

bool ZBundle::ModifyPluginsBundleId(const string& strOldBundleId, const string& strNewBundleId)
{
	vector<string> arrFolders;
	ZFile::EnumFolder(m_strAppFolder.c_str(), true, NULL, [&](bool bFolder, const string& strPath) {
		if (bFolder) {
			if (ZFile::IsPathSuffix(strPath, ".app") || ZFile::IsPathSuffix(strPath, ".appex")) {
				arrFolders.push_back(strPath);
			}
		}
		return false;
	});

	for (const string& strFolder: arrFolders) {
		jvalue jvInfo;
		if (!jvInfo.read_plist_from_file("%s/Info.plist", strFolder.c_str())) {
			if (m_bStrict) {
				ZLog::ErrorV(">>> Can't read Info.plist! %s\n", strFolder.c_str());
				return false;
			}
			ZLog::WarnV(">>> Can't find Plugin's Info.plist! %s\n", strFolder.c_str());
			continue;
		}

		string strOldPIBundleID = jvInfo["CFBundleIdentifier"];
		string strNewPIBundleID = strOldPIBundleID;
		ZUtil::StringReplace(strNewPIBundleID, strOldBundleId, strNewBundleId);
		jvInfo["CFBundleIdentifier"] = strNewPIBundleID;
		ZLog::PrintV(">>> BundleId: \t%s -> %s, Plugin\n", strOldPIBundleID.c_str(), strNewPIBundleID.c_str());

		if (jvInfo.has("WKCompanionAppBundleIdentifier")) {
			string strOldWKCBundleID = jvInfo["WKCompanionAppBundleIdentifier"];
			string strNewWKCBundleID = strOldWKCBundleID;
			ZUtil::StringReplace(strNewWKCBundleID, strOldBundleId, strNewBundleId);
			jvInfo["WKCompanionAppBundleIdentifier"] = strNewWKCBundleID;
			ZLog::PrintV(">>> BundleId: \t%s -> %s, Plugin-WKCompanionAppBundleIdentifier\n", strOldWKCBundleID.c_str(), strNewWKCBundleID.c_str());
		}

		if (jvInfo.has("NSExtension")) {
			if (jvInfo["NSExtension"].has("NSExtensionAttributes")) {
				if (jvInfo["NSExtension"]["NSExtensionAttributes"].has("WKAppBundleIdentifier")) {
					string strOldWKBundleID = jvInfo["NSExtension"]["NSExtensionAttributes"]["WKAppBundleIdentifier"];
					string strNewWKBundleID = strOldWKBundleID;
					ZUtil::StringReplace(strNewWKBundleID, strOldBundleId, strNewBundleId);
					jvInfo["NSExtension"]["NSExtensionAttributes"]["WKAppBundleIdentifier"] = strNewWKBundleID;
					ZLog::PrintV(">>> BundleId: \t%s -> %s, NSExtension-NSExtensionAttributes-WKAppBundleIdentifier\n", strOldWKBundleID.c_str(), strNewWKBundleID.c_str());
				}
			}
		}

		if (!jvInfo.style_write_plist_to_file("%s/Info.plist", strFolder.c_str())) {
			ZLog::ErrorV(">>> Can't write Info.plist! %s\n", strFolder.c_str());
			return false;
		}
	}

	return true;
}

static bool GetPngSize(const string& strData, uint32_t& uWidth, uint32_t& uHeight)
{
	static const uint8_t pngMagic[8] = { 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a };
	if (strData.size() < 24 || 0 != memcmp(strData.data(), pngMagic, 8)) {
		return false;
	}
	const uint8_t* p = (const uint8_t*)strData.data();
	if (0 != memcmp(p + 12, "IHDR", 4)) {
		return false;
	}
	uWidth = ((uint32_t)p[16] << 24) | ((uint32_t)p[17] << 16) | ((uint32_t)p[18] << 8) | p[19];
	uHeight = ((uint32_t)p[20] << 24) | ((uint32_t)p[21] << 16) | ((uint32_t)p[22] << 8) | p[23];
	return (uWidth > 0 && uHeight > 0);
}

bool ZBundle::ChangeAppIcon()
{
	string strIconData;
	if (!ZFile::ReadFile(m_strIconFile.c_str(), strIconData)) {
		ZLog::ErrorV(">>> Can't read icon file! %s\n", m_strIconFile.c_str());
		return false;
	}

	uint32_t uWidth = 0;
	uint32_t uHeight = 0;
	if (!GetPngSize(strIconData, uWidth, uHeight)) {
		ZLog::ErrorV(">>> Invalid icon file! Only PNG format is supported. %s\n", m_strIconFile.c_str());
		return false;
	}
	if (uWidth != uHeight) {
		ZLog::WarnV(">>> Warning: Icon is not square! (%ux%u)\n", uWidth, uHeight);
	}

	jvalue jvInfo;
	if (!jvInfo.read_plist_from_file("%s/Info.plist", m_strAppFolder.c_str())) {
		ZLog::ErrorV(">>> Can't find app's Info.plist! %s\n", m_strAppFolder.c_str());
		return false;
	}

	vector<string> arrIconNames;
	const char* arrIconKeys[] = { "CFBundleIcons", "CFBundleIcons~ipad" };
	for (const char* szKey : arrIconKeys) {
		if (jvInfo.has(szKey) && jvInfo[szKey].has("CFBundlePrimaryIcon")) {
			jvalue& jvPrimary = jvInfo[szKey]["CFBundlePrimaryIcon"];
			if (jvPrimary.has("CFBundleIconFiles") && jvPrimary["CFBundleIconFiles"].is_array()) {
				jvalue& jvFiles = jvPrimary["CFBundleIconFiles"];
				for (size_t i = 0; i < jvFiles.size(); i++) {
					string strName = jvFiles[i];
					if (!strName.empty()) {
						arrIconNames.push_back(strName);
					}
				}
			}
			// iOS 11+ prefers the Assets.car icon referenced by CFBundleIconName;
			// drop it so the replaced PNG files take effect
			jvPrimary.erase("CFBundleIconName");
		}
	}

	if (arrIconNames.empty() && jvInfo.has("CFBundleIconFiles") && jvInfo["CFBundleIconFiles"].is_array()) {
		jvalue& jvFiles = jvInfo["CFBundleIconFiles"];
		for (size_t i = 0; i < jvFiles.size(); i++) {
			string strName = jvFiles[i];
			if (!strName.empty()) {
				arrIconNames.push_back(strName);
			}
		}
	}

	if (arrIconNames.empty() && jvInfo.has("CFBundleIconFile")) {
		string strName = jvInfo["CFBundleIconFile"];
		if (!strName.empty()) {
			arrIconNames.push_back(strName);
		}
	}

	if (arrIconNames.empty()) { // no icon declared at all, create fresh entries
		jvalue jvFiles;
		jvFiles.push_back("AppIcon60x60");
		jvInfo["CFBundleIcons"]["CFBundlePrimaryIcon"]["CFBundleIconFiles"] = jvFiles;
		jvInfo["CFBundleIcons~ipad"]["CFBundlePrimaryIcon"]["CFBundleIconFiles"] = jvFiles;
		arrIconNames.push_back("AppIcon60x60");
	}

	// overwrite every bundle-root png matching a declared icon name prefix
	vector<string> arrIconFiles;
	ZFile::EnumFolder(m_strAppFolder.c_str(), false, NULL, [&](bool bFolder, const string& strPath) {
		if (!bFolder && ZFile::IsPathSuffix(strPath, ".png")) {
			string strBaseName = ZUtil::GetBaseName(strPath.c_str());
			for (const string& strName : arrIconNames) {
				if (0 == strncmp(strBaseName.c_str(), strName.c_str(), strName.size())) {
					arrIconFiles.push_back(strPath);
					break;
				}
			}
		}
		return false;
	});

	if (arrIconFiles.empty()) { // declared but missing on disk
		arrIconFiles.push_back(m_strAppFolder + "/" + arrIconNames[0] + "@2x.png");
	}

	int nReplaced = 0;
	for (const string& strPath : arrIconFiles) {
		if (ZFile::WriteFile(strPath.c_str(), strIconData)) {
			nReplaced++;
			ZLog::DebugV("\t\tIcon: %s\n", strPath.substr(m_strAppFolder.size() + 1).c_str());
		} else {
			ZLog::WarnV(">>> Warning: Can't write icon file! %s\n", strPath.c_str());
		}
	}
	if (0 == nReplaced) {
		ZLog::ErrorV(">>> Can't write any icon file!\n");
		return false;
	}

	if (!jvInfo.style_write_plist_to_file("%s/Info.plist", m_strAppFolder.c_str())) {
		ZLog::ErrorV(">>> Can't write app's Info.plist! %s\n", m_strAppFolder.c_str());
		return false;
	}

	ZLog::PrintV(">>> AppIcon: \t%s (%ux%u) -> %d file(s)\n", ZUtil::GetBaseName(m_strIconFile.c_str()), uWidth, uHeight, nReplaced);
	return true;
}

bool ZBundle::ModifyBundleInfo(const string& strBundleId, const string& strBundleVersion, const string& strDisplayName)
{
	jvalue jvInfo;
	if (!jvInfo.read_plist_from_file("%s/Info.plist", m_strAppFolder.c_str())) {
		ZLog::ErrorV(">>> Can't find app's Info.plist! %s\n", m_strAppFolder.c_str());
		return false;
	}

	if (!strBundleId.empty()) {
		string strOldBundleId = jvInfo["CFBundleIdentifier"];
		jvInfo["CFBundleIdentifier"] = strBundleId;
		ZLog::PrintV(">>> BundleId: \t%s -> %s\n", strOldBundleId.c_str(), strBundleId.c_str());
		if (!ModifyPluginsBundleId(strOldBundleId, strBundleId)) {
			return false;
		}
	}

	if (!strDisplayName.empty()) {

		string strNewDisplayName = strDisplayName;

#ifdef _WIN32
		iconv ic;
		strNewDisplayName = ic.A2U8(strDisplayName);
#endif

		string strOldDisplayName = jvInfo["CFBundleDisplayName"];
		if (strOldDisplayName.empty()) {
			strOldDisplayName = jvInfo["CFBundleName"].as_cstr();
		}

		jvInfo["CFBundleName"] = strNewDisplayName;
		jvInfo["CFBundleDisplayName"] = strNewDisplayName;

		jvalue jvInfoStrings;
		if (jvInfoStrings.read_plist_from_file("%s/zh_CN.lproj/InfoPlist.strings", m_strAppFolder.c_str())) {
			jvInfoStrings["CFBundleName"] = strNewDisplayName;
			jvInfoStrings["CFBundleDisplayName"] = strNewDisplayName;
			jvInfoStrings.style_write_plist_to_file("%s/zh_CN.lproj/InfoPlist.strings", m_strAppFolder.c_str());
		}

		jvInfoStrings.clear();
		if (jvInfoStrings.read_plist_from_file("%s/zh-Hans.lproj/InfoPlist.strings", m_strAppFolder.c_str())) {
			jvInfoStrings["CFBundleName"] = strNewDisplayName;
			jvInfoStrings["CFBundleDisplayName"] = strNewDisplayName;
			jvInfoStrings.style_write_plist_to_file("%s/zh-Hans.lproj/InfoPlist.strings", m_strAppFolder.c_str());
		}

#ifdef _WIN32
		strOldDisplayName = ic.U82A(strOldDisplayName);
		strNewDisplayName = ic.U82A(strNewDisplayName);
#endif

		ZLog::PrintV(">>> BundleName: %s -> %s\n", strOldDisplayName.c_str(), strNewDisplayName.c_str());
	}

	if (!strBundleVersion.empty()) {
		string strOldBundleVersion = jvInfo["CFBundleVersion"];
		jvInfo["CFBundleVersion"] = strBundleVersion;
		jvInfo["CFBundleShortVersionString"] = strBundleVersion;
		ZLog::PrintV(">>> BundleVersion: %s -> %s\n", strOldBundleVersion.c_str(), strBundleVersion.c_str());
	}

	if (!jvInfo.style_write_plist_to_file("%s/Info.plist", m_strAppFolder.c_str())) {
		ZLog::ErrorV(">>> Can't write app's Info.plist! %s\n", m_strAppFolder.c_str());
		return false;
	}
	return true;
}

void ZBundle::ApplyAppModifications()
{
	// FASTSIGN: remove chosen nested bundles (extensions the profile can't support, App Clips, ...).
	for (const string& strRel : m_setRemoveBundles) {
		if (strRel.empty() || '/' == strRel[0] || string::npos != strRel.find("..")) {
			ZLog::WarnV(">>> Ignoring unsafe bundle path: %s\n", strRel.c_str());
			continue;
		}
		string strPath = m_strAppFolder + "/" + strRel;
		if (ZFile::IsFolder(strPath.c_str())) {
			ZFile::RemoveFolder(strPath.c_str());
			ZLog::PrintV(">>> Removed %s\n", strRel.c_str());
			m_bForceSign = true;
		}
	}


	if (m_bEnableDocuments) {
		jvalue jvInfo;
		jvInfo.read_plist_from_file("%s/Info.plist", m_strAppFolder.c_str());
		jvInfo["UISupportsDocumentBrowser"] = true;
		jvInfo["UIFileSharingEnabled"] = true;
		jvInfo.style_write_plist_to_file("%s/Info.plist", m_strAppFolder.c_str());
		m_bForceSign = true;
		ZLog::Print(">>> Enabled documents support\n");
	}

	if (!m_strMinVersion.empty()) {
		jvalue jvInfo;
		jvInfo.read_plist_from_file("%s/Info.plist", m_strAppFolder.c_str());
		string strOldVersion = jvInfo["MinimumOSVersion"];
		jvInfo["MinimumOSVersion"] = m_strMinVersion;
		jvInfo.style_write_plist_to_file("%s/Info.plist", m_strAppFolder.c_str());
		m_bForceSign = true;
		ZLog::PrintV(">>> MinimumOSVersion: %s -> %s\n", strOldVersion.c_str(), m_strMinVersion.c_str());
	}

	if (m_bRemoveExtensions) {
		const char* extDirs[] = {"PlugIns", "Extensions"};
		for (const char* dir : extDirs) {
			string strPath = m_strAppFolder + "/" + dir;
			if (ZFile::IsFolder(strPath.c_str())) {
				ZFile::RemoveFolder(strPath.c_str());
				ZLog::PrintV(">>> Removed %s\n", dir);
				m_bForceSign = true;
			}
		}
	}

	if (m_bRemoveWatchApp) {
		const char* watchDirs[] = {"Watch", "WatchKit", "com.apple.WatchPlaceholder"};
		for (const char* dir : watchDirs) {
			string strPath = m_strAppFolder + "/" + dir;
			if (ZFile::IsFolder(strPath.c_str())) {
				ZFile::RemoveFolder(strPath.c_str());
				ZLog::PrintV(">>> Removed %s\n", dir);
				m_bForceSign = true;
			}
		}
	}

	if (m_bRemoveUISupportedDevices) {
		jvalue jvInfo;
		jvInfo.read_plist_from_file("%s/Info.plist", m_strAppFolder.c_str());
		if (jvInfo.has("UISupportedDevices")) {
			jvInfo.erase("UISupportedDevices");
			jvInfo.style_write_plist_to_file("%s/Info.plist", m_strAppFolder.c_str());
			m_bForceSign = true;
			ZLog::Print(">>> Removed UISupportedDevices\n");
		}
	}
}

bool ZBundle::SignFolder(ZSignAsset* pSignAsset,
							const string& strFolder,
							const string& strBundleId,
							const string& strBundleVersion,
							const string& strDisplayName,
							const vector<string>& arrInjectDylibs,
							const vector<string>& arrRemoveDylibNames,
							bool bForce,
							bool bWeakInject,
							bool bEnableCache,
							bool bRemoveProvision)
{
	m_bForceSign = bForce;
	m_pSignAsset = pSignAsset;
	m_bWeakInject = bWeakInject;
	m_bRemoveProvision = bRemoveProvision;
	m_setRemoveDylibs.clear();
	for (const string& name : arrRemoveDylibNames) {
		if (name.find('/') != string::npos) {
			m_setRemoveDylibs.insert(name);
		} else {
			m_setRemoveDylibs.insert("@executable_path/" + name);
		}
	}
	if (NULL == m_pSignAsset) {
		return false;
	}

	if (!FindAppFolder(strFolder, m_strAppFolder)) {
		ZLog::ErrorV(">>> Can't find app folder! %s\n", strFolder.c_str());
		return false;
	}

	ApplyAppModifications();

	if (!m_strIconFile.empty()) {
		m_bForceSign = true;
		if (!ChangeAppIcon()) {
			return false;
		}
	}

	if (!strBundleId.empty() || !strDisplayName.empty() || !strBundleVersion.empty()) {
		m_bForceSign = true;
		if (!ModifyBundleInfo(strBundleId, strBundleVersion, strDisplayName)) {
			return false;
		}
	}

	ZFile::RemoveFileV("%s/embedded.mobileprovision", m_strAppFolder.c_str());
	if (!pSignAsset->m_strProvData.empty()) {
		if (!ZFile::WriteFileV(pSignAsset->m_strProvData, "%s/embedded.mobileprovision", m_strAppFolder.c_str())) { // embedded.mobileprovision
			ZLog::ErrorV(">>> Can't write embedded.mobileprovision!\n");
			return false;
		}
	}

	if (!arrInjectDylibs.empty()) {
		m_bForceSign = true;
		for (const string& strDylibFile : arrInjectDylibs) {
			string strFileName = ZUtil::GetBaseName(strDylibFile.c_str());
			if (ZFile::CopyFileV(strDylibFile.c_str(), "%s/%s", m_strAppFolder.c_str(), strFileName.c_str())) {
				m_arrInjectDylibs.push_back("@executable_path/" + strFileName);
				m_arrInjectDylibNames.push_back(strFileName);
			}
		}
	}

	string strCacheName;
	ZSHA::SHA1Text(m_strAppFolder, strCacheName);
	if (!ZFile::IsFileExistsV("./.zsign_cache/%s.json", strCacheName.c_str())) {
		m_bForceSign = true;
	}

	jvalue jvRoot;
	if (m_bForceSign) {
		jvRoot["path"] = "/";
		jvRoot["root"] = m_strAppFolder;
		if (!GetSignFolderInfo(m_strAppFolder, jvRoot, true)) {
			ZLog::ErrorV(">>> Can't get BundleID, BundleVersion, or BundleExecute in Info.plist! %s\n", m_strAppFolder.c_str());
			return false;
		}
		if (!GetObjectsToSign(m_strAppFolder, jvRoot)) {
			return false;
		}
		GetNodeChangedFiles(jvRoot);
	} else {
		jvRoot.read_from_file("./.zsign_cache/%s.json", strCacheName.c_str());
	}

	string strAppName = jvRoot["name"];

#ifdef _WIN32
	iconv ic;
	strAppName = ic.U82A(strAppName);
#endif

	ZLog::PrintV(">>> Signing: \t%s ...\n", m_strAppFolder.c_str());
	ZLog::PrintV(">>> AppName: \t%s\n", strAppName.c_str());
	ZLog::PrintV(">>> BundleId: \t%s\n", jvRoot["bundle_id"].as_cstr());
	ZLog::PrintV(">>> Version: \t%s\n", jvRoot["bundle_version"].as_cstr());
	ZLog::PrintV(">>> TeamId: \t%s\n", m_pSignAsset->m_strTeamId.c_str());
	ZLog::PrintV(">>> SubjectCN: \t%s\n", m_pSignAsset->m_strSubjectCN.c_str());
	ZLog::PrintV(">>> ReadCache: \t%s\n", m_bForceSign ? "NO" : "YES");

	if (SignNode(jvRoot)) {
		if (bEnableCache) {
			ZFile::CreateFolder("./.zsign_cache");
			jvRoot.style_write_to_file("./.zsign_cache/%s.json", strCacheName.c_str());
		}
		return true;
	}

	return false;
}

bool ZBundle::SignFolder(list<ZSignAsset>* pSignAssets,
						const string& strFolder,
						const string& strBundleId,
						const string& strBundleVersion,
						const string& strDisplayName,
						const vector<string>& arrInjectDylibs,
						const vector<string>& arrRemoveDylibNames,
						bool bForce,
						bool bWeakInject,
						bool bEnableCache,
						bool bRemoveProvision)
{
	m_pSignAssets = pSignAssets;
	return SignFolder(&m_pSignAssets->front(), strFolder, strBundleId, strBundleVersion, strDisplayName, arrInjectDylibs, arrRemoveDylibNames, bForce, bWeakInject, bEnableCache, bRemoveProvision);
}
