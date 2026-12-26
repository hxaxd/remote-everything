package com.remoteeverything.core.store

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

object AtomicFile {
    fun write(file: File, contents: ByteArray) {
        file.parentFile?.mkdirs()
        val temporary = File(file.parentFile, file.name + ".new")
        try {
            temporary.outputStream().use {
                it.write(contents)
                it.fd.sync()
            }
            Files.move(temporary.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } catch (failure: IOException) {
            temporary.delete()
            throw failure
        }
    }

    fun read(file: File): ByteArray? = if (file.isFile) file.readBytes() else null

    fun delete(file: File) {
        if (file.exists() && !file.delete()) {
            throw IOException("could not delete ${file.name}")
        }
    }
}
