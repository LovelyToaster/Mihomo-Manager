#include <jni.h>

#include <cerrno>
#include <csignal>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

namespace {

// Keep the Android VpnService descriptor away from the low descriptors used
// by the Go runtime and by the stdout/stderr pipes created below.
constexpr int kTunFd = 251;

std::string toString(JNIEnv* env, jstring value) {
  if (value == nullptr) return {};
  const char* chars = env->GetStringUTFChars(value, nullptr);
  std::string result = chars == nullptr ? std::string() : std::string(chars);
  if (chars != nullptr) env->ReleaseStringUTFChars(value, chars);
  return result;
}

jlongArray makeResult(JNIEnv* env, pid_t pid, int stdoutFd, int stderrFd) {
  jlong values[3] = {static_cast<jlong>(pid), stdoutFd, stderrFd};
  jlongArray result = env->NewLongArray(3);
  if (result != nullptr) env->SetLongArrayRegion(result, 0, 3, values);
  return result;
}

}  // namespace

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_mihomo_manager_mihomo_1manager_NativeProcess_start(
    JNIEnv* env,
    jclass,
    jstring corePathValue,
    jstring workDirValue,
    jstring configPathValue,
    jint tunFd) {
  const std::string corePath = toString(env, corePathValue);
  const std::string workDir = toString(env, workDirValue);
  const std::string configPath = toString(env, configPathValue);
  if (corePath.empty() || workDir.empty() || configPath.empty()) return nullptr;

  int stdoutPipe[2] = {-1, -1};
  int stderrPipe[2] = {-1, -1};
  if (pipe(stdoutPipe) != 0 || pipe(stderrPipe) != 0) {
    if (stdoutPipe[0] >= 0) close(stdoutPipe[0]);
    if (stdoutPipe[1] >= 0) close(stdoutPipe[1]);
    if (stderrPipe[0] >= 0) close(stderrPipe[0]);
    if (stderrPipe[1] >= 0) close(stderrPipe[1]);
    return nullptr;
  }

  const pid_t pid = fork();
  if (pid < 0) {
    close(stdoutPipe[0]);
    close(stdoutPipe[1]);
    close(stderrPipe[0]);
    close(stderrPipe[1]);
    return nullptr;
  }

  if (pid == 0) {
    close(stdoutPipe[0]);
    close(stderrPipe[0]);
    dup2(stdoutPipe[1], STDOUT_FILENO);
    dup2(stderrPipe[1], STDERR_FILENO);
    close(stdoutPipe[1]);
    close(stderrPipe[1]);

    if (tunFd > 0) {
      if (dup2(tunFd, kTunFd) < 0) _exit(126);
      const int flags = fcntl(kTunFd, F_GETFD);
      if (flags >= 0) fcntl(kTunFd, F_SETFD, flags & ~FD_CLOEXEC);
      if (tunFd != kTunFd) close(tunFd);
    }

    if (chdir(workDir.c_str()) != 0) {
      const int error = errno;
      dprintf(STDERR_FILENO,
              "Mihomo chdir failed: %s (errno=%d, path=%s)\n",
              strerror(error), error, workDir.c_str());
      _exit(126);
    }
    execl(corePath.c_str(), corePath.c_str(), "-d", workDir.c_str(), "-f",
          configPath.c_str(), static_cast<char*>(nullptr));
    const int error = errno;
    dprintf(STDERR_FILENO,
            "Mihomo exec failed: %s (errno=%d, path=%s)\n",
            strerror(error), error, corePath.c_str());
    _exit(127);
  }

  close(stdoutPipe[1]);
  close(stderrPipe[1]);
  if (tunFd > 0) close(tunFd);
  return makeResult(env, pid, stdoutPipe[0], stderrPipe[0]);
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_mihomo_manager_mihomo_1manager_NativeProcess_stop(
    JNIEnv*, jclass, jint pid) {
  if (pid <= 0) return JNI_TRUE;
  return kill(static_cast<pid_t>(pid), SIGTERM) == 0 ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jint JNICALL
Java_com_mihomo_manager_mihomo_1manager_NativeProcess_waitFor(
    JNIEnv*, jclass, jint pid) {
  if (pid <= 0) return -1;
  int status = 0;
  if (waitpid(static_cast<pid_t>(pid), &status, 0) < 0) return -1;
  if (WIFEXITED(status)) return WEXITSTATUS(status);
  if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
  return -1;
}
