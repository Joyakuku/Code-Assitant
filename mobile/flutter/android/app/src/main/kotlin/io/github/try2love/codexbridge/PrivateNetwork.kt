// The existing Go library exports these JNI names independently of applicationId.
package io.github.try2love.codexbridge

object PrivateNetwork {
    @JvmStatic external fun start(spec: String, key: ByteArray): Int
    @JvmStatic external fun status(login: Int): String
    @JvmStatic external fun park(): Int
    @JvmStatic external fun wake(host: String): Int
    @JvmStatic external fun stop()
}
