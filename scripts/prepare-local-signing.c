// Build-time only; intentionally never linked into or packaged in the app.
// Only the calling user's private NotiHeader profile is permitted. No CLI secrets,
// logging of secrets, default keychain, UI, trust setting or credential search.
#include <Security/Security.h>
#include <CoreFoundation/CoreFoundation.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/resource.h>
#include <pwd.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <limits.h>

static int denied(const char *msg) { fprintf(stderr,"local-signing: %s; no signing attempted.\n",msg); return 2; }
static int osfail(const char *stage,OSStatus code) { fprintf(stderr,"local-signing: %s failed (OSStatus %d); no interactive fallback.\n",stage,(int)code); return 3; }
static int guarded(const struct stat *s,uid_t uid,mode_t type,mode_t mode) {
  return (s->st_mode&S_IFMT)==type && s->st_uid==uid && (s->st_mode&07777)==mode && (type==S_IFDIR || s->st_nlink==1);
}
static void erase(void *p,size_t size) { volatile unsigned char *q=p; while(size--) *q++=0; }
static int valid(const unsigned char *p,size_t n) {
  if(n!=65 || p[64]!='\n') return 0;
  for(size_t i=0;i<64;i++) if(!((p[i]>='a' && p[i]<='f') || (p[i]>='0' && p[i]<='9'))) return 0;
  return 1;
}
int main(int argc,char **argv) {
  if(argc==2 && !strcmp(argv[1],"--test-format")) {
    unsigned char fake[66]; memset(fake,'a',sizeof(fake)); fake[64]='\n';
    if(!valid(fake,65) || valid(fake,64) || valid(fake,66)) return 1;
    fake[64]='\r'; if(valid(fake,65)) return 1;
    fake[64]='\n'; fake[0]='x'; if(valid(fake,65)) return 1;
    puts("local-signing: fabricated format tests passed"); return 0;
  }
  int statusOnly=argc==2 && !strcmp(argv[1],"--status");
  int requireUnlocked=argc==2 && !strcmp(argv[1],"--require-unlocked");
  if(argc!=1 && !statusOnly && !requireUnlocked) return denied("unexpected arguments");
  struct rlimit no_core={0,0}; if(setrlimit(RLIMIT_CORE,&no_core)) return denied("cannot disable core dump");
  uid_t uid=getuid(); struct passwd *pw=getpwuid(uid);
  const char *envHome=getenv("HOME");
  if(uid==0 || geteuid()!=uid || !pw || !pw->pw_dir || !envHome || strcmp(pw->pw_dir,envHome))
    return denied("not using the regular account home");
  char profile[PATH_MAX],db[PATH_MAX],resolved[PATH_MAX]; struct stat ps,ds,actual;
  if(snprintf(profile,sizeof(profile),"%s/Library/Application Support/NotiHeaderLocalUpdateV2",pw->pw_dir)>=(int)sizeof(profile) ||
     snprintf(db,sizeof(db),"%s/signing.keychain-db",profile)>=(int)sizeof(db) ||
     !realpath(profile,resolved) || strcmp(profile,resolved)) return denied("invalid dedicated directory");
  int dir=open(profile,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
  if(dir<0 || fstat(dir,&ps) || !guarded(&ps,uid,S_IFDIR,0700) ||
     fstatat(dir,"signing.keychain-db",&ds,AT_SYMLINK_NOFOLLOW) || !guarded(&ds,uid,S_IFREG,0600))
    return denied("unexpected dedicated profile or keychain metadata");
  OSStatus rc=SecKeychainSetUserInteractionAllowed(false); if(rc) return osfail("disable UI",rc);
  SecKeychainRef kc=NULL; rc=SecKeychainOpen(db,&kc); if(rc || !kc) return osfail("open dedicated keychain",rc);
  char path[PATH_MAX]; UInt32 pathLen=sizeof(path);
  rc=SecKeychainGetPath(kc,&pathLen,path);
  if(rc || pathLen>=sizeof(path)) return denied("cannot verify keychain location");
  path[pathLen]=0;
  if(strcmp(path,db) || lstat(path,&actual) || ds.st_dev!=actual.st_dev || ds.st_ino!=actual.st_ino)
    return denied("keychain location mismatch");
  SecKeychainStatus before=0,after=0; rc=SecKeychainGetStatus(kc,&before);
  if(rc) return osfail("query dedicated state",rc);
  printf("local-signing: dedicated keychain was %s\n",(before&kSecUnlockStateStatus)?"unlocked":"locked");
  if(statusOnly || requireUnlocked) { CFRelease(kc);close(dir);
    if(requireUnlocked && !(before&kSecUnlockStateStatus)) return denied("keychain locked before signing");
    return 0; }
  int fd=openat(dir,"keychain-unlock",O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC); struct stat seed;
  if(fd<0 || fstat(fd,&seed) || !guarded(&seed,uid,S_IFREG,0600) || seed.st_size!=65)
    return denied("unlock material unavailable or unexpected metadata");
  unsigned char bytes[66]={0}; size_t size=0;
  while(size<sizeof(bytes)) { ssize_t n=read(fd,bytes+size,sizeof(bytes)-size); if(n<0 && errno==EINTR) continue; if(n<0){erase(bytes,sizeof(bytes));return denied("material read failed");} if(!n) break; size+=(size_t)n; }
  close(fd);close(dir);
  if(!valid(bytes,size)){erase(bytes,sizeof(bytes));return denied("unlock material format mismatch");}
  // The initializer's shell read strips exactly one LF from openssl's 64 hex bytes.
  // Never retry other lengths or inspect any other account, password or keychain.
  rc=SecKeychainUnlock(kc,64,bytes,true); erase(bytes,sizeof(bytes));
  if(rc) {CFRelease(kc);return osfail("dedicated noninteractive unlock",rc);}
  rc=SecKeychainGetStatus(kc,&after); CFRelease(kc);
  if(rc) return osfail("verify dedicated state",rc);
  if(!(after&kSecUnlockStateStatus)) return denied("keychain remains locked");
  puts("local-signing: verified dedicated keychain unlocked"); return 0;
}
