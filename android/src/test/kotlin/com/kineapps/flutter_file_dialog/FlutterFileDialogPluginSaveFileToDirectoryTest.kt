// Copyright (c) 2026 KineApps. All rights reserved.
//
// This source code is licensed under the BSD-style license found in the
// LICENSE file in the root directory of this source tree.

package com.kineapps.flutter_file_dialog

import android.app.Activity
import android.content.ContentResolver
import android.net.Uri
import android.os.Looper
import android.os.ParcelFileDescriptor
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito.mock
import org.mockito.Mockito.times
import org.mockito.Mockito.verify
import org.mockito.Mockito.verifyNoMoreInteractions
import org.mockito.Mockito.`when`
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.io.IOException
import java.io.OutputStream
import java.nio.channels.FileChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28], manifest = Config.NONE)
class FlutterFileDialogPluginSaveFileToDirectoryTest {

    private val directoryUri = Uri.parse("content://test/tree/dir")
    private val fileUri = Uri.parse("content://test/document/file.txt")
    private val bytes = byteArrayOf(0, 1, 2, 127, -1)

    private val contentResolver = mock(ContentResolver::class.java)
    private val activity = mock(Activity::class.java).apply {
        `when`(this.contentResolver).thenReturn(this@FlutterFileDialogPluginSaveFileToDirectoryTest.contentResolver)
    }
    private var createThread: Thread? = null
    private var openThread: Thread? = null

    private val rootDir = mock(DocumentFile::class.java).apply {
        val doc = mock(DocumentFile::class.java).apply {
            `when`(this.uri).thenReturn(fileUri)
        }
        `when`(createFile("text/plain", "file.txt")).thenAnswer {
            createThread = Thread.currentThread()
            doc
        }
    }

    private val plugin = newPlugin { _, dir ->
        if (dir == directoryUri) rootDir else null
    }

    private fun newPlugin(resolver: TreeDirectoryResolver): FlutterFileDialogPlugin =
            FlutterFileDialogPlugin(resolver).apply {
                val binding = mock(ActivityPluginBinding::class.java)
                `when`(binding.activity).thenReturn(activity)
                onAttachedToActivity(binding)
            }

    private fun givenOutputStream(outputStream: OutputStream?) {
        `when`(contentResolver.openOutputStream(fileUri, "wt")).thenAnswer {
            openThread = Thread.currentThread()
            outputStream
        }
    }

    private fun givenOpeningFails(error: Exception) {
        `when`(contentResolver.openOutputStream(fileUri, "wt")).thenAnswer { throw error }
    }

    private fun startSaveFileToDirectory(
            targetPlugin: FlutterFileDialogPlugin = plugin,
            fileName: String = "file.txt"
    ): FakeMethodChannelResult {
        val result = FakeMethodChannelResult()
        targetPlugin.onMethodCall(
                MethodCall("saveFileToDirectory", mapOf(
                        "directory" to directoryUri.toString(),
                        "mimeType" to "text/plain",
                        "fileName" to fileName,
                        "data" to bytes)),
                result)
        return result
    }

    private fun callSaveFileToDirectory(
            targetPlugin: FlutterFileDialogPlugin = plugin,
            fileName: String = "file.txt"
    ): FakeMethodChannelResult =
            startSaveFileToDirectory(targetPlugin, fileName).apply { awaitCompletion() }

    private fun verifyOnlyOpenedOutputStream() {
        verify(contentResolver).openOutputStream(fileUri, "wt")
        verifyNoMoreInteractions(contentResolver)
    }

    @Test
    fun `saveFileToDirectory - should write to a parcel pipe without accessing its channel`() {
        // GIVEN: Robolectric backs createPipe with a regular file, not a native pipe.
        // Reject channel access explicitly; native ESPIPE behavior needs a device test.
        val pipe = ParcelFileDescriptor.createPipe()
        ParcelFileDescriptor.AutoCloseInputStream(pipe[0]).use { inputStream ->
            val outputStream = object : ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]) {
                override fun getChannel(): FileChannel {
                    throw AssertionError("A pipe must not be truncated")
                }
            }
            outputStream.use {
                givenOutputStream(outputStream)

                // WHEN
                val result = callSaveFileToDirectory()

                // THEN
                assertArrayEquals(bytes, inputStream.readBytes())
                assertEquals(1, result.completionCount)
                assertEquals(1, result.successCount)
                assertEquals(fileUri.path, result.lastSuccessValue)
                verifyOnlyOpenedOutputStream()
            }
        }
    }

    @Test
    fun `saveFileToDirectory - should create and write the file off the main thread and reply on the main thread`() {
        // GIVEN
        givenOutputStream(RecordingOutputStream())

        // WHEN
        val result = startSaveFileToDirectory()

        // THEN
        assertEquals(0, result.completionCount)
        result.awaitCompletion()
        val mainThread = Looper.getMainLooper().thread
        assertNotEquals(mainThread, createThread)
        assertNotEquals(mainThread, openThread)
        assertEquals(mainThread, result.completionThread)
        assertEquals(1, result.successCount)
        assertEquals(fileUri.path, result.lastSuccessValue)
    }

    @Test
    fun `saveFileToDirectory - should flush and close a non-file stream`() {
        // GIVEN
        val outputStream = RecordingOutputStream()
        givenOutputStream(outputStream)

        // WHEN
        val result = callSaveFileToDirectory()

        // THEN
        assertArrayEquals(bytes, outputStream.toByteArray())
        assertEquals(listOf("flush", "close"), outputStream.events)
        assertEquals(1, result.completionCount)
        assertEquals(1, result.successCount)
        assertEquals(fileUri.path, result.lastSuccessValue)
        verifyOnlyOpenedOutputStream()
    }

    @Test
    fun `saveFileToDirectory - should reply save_file_failed when openOutputStream returns null`() {
        // GIVEN
        givenOutputStream(null)

        // WHEN
        val result = callSaveFileToDirectory()

        // THEN
        assertEquals(1, result.completionCount)
        assertEquals("save_file_failed", result.lastErrorCode)
        assertEquals("openOutputStream returned null", result.lastErrorMessage)
        verifyOnlyOpenedOutputStream()
    }

    @Test
    fun `saveFileToDirectory - should reply save_file_failed when opening fails`() {
        // GIVEN
        givenOpeningFails(IOException("Provider failed"))

        // WHEN
        val result = callSaveFileToDirectory()

        // THEN
        assertEquals(1, result.completionCount)
        assertEquals("save_file_failed", result.lastErrorCode)
        assertEquals("Provider failed", result.lastErrorMessage)
        verifyOnlyOpenedOutputStream()
    }

    @Test
    fun `saveFileToDirectory - should reply security_exception when access is denied`() {
        // GIVEN
        givenOpeningFails(SecurityException("Access denied"))

        // WHEN
        val result = callSaveFileToDirectory()

        // THEN
        assertEquals(1, result.completionCount)
        assertEquals("security_exception", result.lastErrorCode)
        assertEquals("Access denied", result.lastErrorMessage)
        verifyOnlyOpenedOutputStream()
    }

    @Test
    fun `saveFileToDirectory - should reject invalid relative fileName`() {
        val result = startSaveFileToDirectory(fileName = "../escape.txt")

        assertEquals(1, result.completionCount)
        assertEquals("invalid_arguments", result.lastErrorCode)
        assertEquals("Invalid 'fileName'", result.lastErrorMessage)
    }

    @Test
    fun `saveFileToDirectory - should create missing subdirectories off main thread and reuse cache`() {
        val treeRoot = mock(DocumentFile::class.java)
        val reportsDir = mock(DocumentFile::class.java)
        val yearDir = mock(DocumentFile::class.java)
        val firstDoc = mock(DocumentFile::class.java)
        val secondDoc = mock(DocumentFile::class.java)
        val firstUri = Uri.parse("content://test/document/reports/2026/a.txt")
        val secondUri = Uri.parse("content://test/document/reports/2026/b.txt")
        `when`(firstDoc.uri).thenReturn(firstUri)
        `when`(secondDoc.uri).thenReturn(secondUri)
        `when`(treeRoot.findFile("reports")).thenReturn(null)
        `when`(treeRoot.createDirectory("reports")).thenReturn(reportsDir)
        `when`(reportsDir.findFile("2026")).thenReturn(null)
        `when`(reportsDir.createDirectory("2026")).thenReturn(yearDir)
        `when`(yearDir.createFile("text/plain", "a.txt")).thenReturn(firstDoc)
        `when`(yearDir.createFile("text/plain", "b.txt")).thenReturn(secondDoc)

        val firstOut = RecordingOutputStream()
        val secondOut = RecordingOutputStream()
        `when`(contentResolver.openOutputStream(firstUri, "wt")).thenReturn(firstOut)
        `when`(contentResolver.openOutputStream(secondUri, "wt")).thenReturn(secondOut)

        var resolveThread: Thread? = null
        var resolveCount = 0
        val subdirPlugin = newPlugin { _, dir ->
            resolveThread = Thread.currentThread()
            resolveCount++
            if (dir == directoryUri) treeRoot else null
        }

        val firstResult = callSaveFileToDirectory(subdirPlugin, "reports/2026/a.txt")
        val secondResult = callSaveFileToDirectory(subdirPlugin, "reports/2026/b.txt")

        val mainThread = Looper.getMainLooper().thread
        assertNotEquals(mainThread, resolveThread)
        assertEquals(mainThread, firstResult.completionThread)
        assertEquals(1, resolveCount)
        assertEquals(firstUri.path, firstResult.lastSuccessValue)
        assertEquals(secondUri.path, secondResult.lastSuccessValue)
        assertArrayEquals(bytes, firstOut.toByteArray())
        assertArrayEquals(bytes, secondOut.toByteArray())
        verify(treeRoot, times(1)).createDirectory("reports")
        verify(reportsDir, times(1)).createDirectory("2026")
    }

    @Test
    fun `saveFileToDirectory - should deduplicate concurrent subdirectory creation`() {
        val treeRoot = mock(DocumentFile::class.java)
        val imagesDir = mock(DocumentFile::class.java)
        val firstDoc = mock(DocumentFile::class.java)
        val secondDoc = mock(DocumentFile::class.java)
        val firstUri = Uri.parse("content://test/document/images/1.txt")
        val secondUri = Uri.parse("content://test/document/images/2.txt")
        `when`(firstDoc.uri).thenReturn(firstUri)
        `when`(secondDoc.uri).thenReturn(secondUri)

        val creationStarted = CountDownLatch(1)
        val allowCreationFinish = CountDownLatch(1)
        `when`(treeRoot.findFile("images")).thenReturn(null)
        `when`(treeRoot.createDirectory("images")).thenAnswer {
            creationStarted.countDown()
            allowCreationFinish.await(5, TimeUnit.SECONDS)
            imagesDir
        }
        `when`(imagesDir.createFile("text/plain", "1.txt")).thenReturn(firstDoc)
        `when`(imagesDir.createFile("text/plain", "2.txt")).thenReturn(secondDoc)
        `when`(contentResolver.openOutputStream(firstUri, "wt")).thenReturn(RecordingOutputStream())
        `when`(contentResolver.openOutputStream(secondUri, "wt")).thenReturn(RecordingOutputStream())

        val subdirPlugin = newPlugin { _, dir -> if (dir == directoryUri) treeRoot else null }

        val firstResult = startSaveFileToDirectory(subdirPlugin, "images/1.txt")
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(true, creationStarted.await(5, TimeUnit.SECONDS))
        val secondResult = startSaveFileToDirectory(subdirPlugin, "images/2.txt")
        shadowOf(Looper.getMainLooper()).idle()
        Thread.sleep(50)
        allowCreationFinish.countDown()

        firstResult.awaitCompletion()
        secondResult.awaitCompletion()

        assertEquals(firstUri.path, firstResult.lastSuccessValue)
        assertEquals(secondUri.path, secondResult.lastSuccessValue)
        verify(treeRoot, times(1)).createDirectory("images")
    }

    @Test
    fun `saveFileToDirectory - should re-resolve directory when cached directory becomes stale`() {
        val treeRoot = mock(DocumentFile::class.java)
        val staleDir = mock(DocumentFile::class.java)
        val freshDir = mock(DocumentFile::class.java)
        val firstDoc = mock(DocumentFile::class.java)
        val secondDoc = mock(DocumentFile::class.java)
        val firstUri = Uri.parse("content://test/document/reports/a.txt")
        val secondUri = Uri.parse("content://test/document/reports/b.txt")
        `when`(firstDoc.uri).thenReturn(firstUri)
        `when`(secondDoc.uri).thenReturn(secondUri)

        `when`(treeRoot.findFile("reports")).thenReturn(null)
        `when`(treeRoot.createDirectory("reports")).thenReturn(staleDir, freshDir)
        `when`(staleDir.createFile("text/plain", "a.txt")).thenReturn(firstDoc)
        `when`(staleDir.createFile("text/plain", "b.txt")).thenReturn(null)
        `when`(freshDir.createFile("text/plain", "b.txt")).thenReturn(secondDoc)
        `when`(contentResolver.openOutputStream(firstUri, "wt")).thenReturn(RecordingOutputStream())
        `when`(contentResolver.openOutputStream(secondUri, "wt")).thenReturn(RecordingOutputStream())

        val subdirPlugin = newPlugin { _, dir -> if (dir == directoryUri) treeRoot else null }

        val firstResult = callSaveFileToDirectory(subdirPlugin, "reports/a.txt")
        val secondResult = callSaveFileToDirectory(subdirPlugin, "reports/b.txt")

        assertEquals(firstUri.path, firstResult.lastSuccessValue)
        assertEquals(secondUri.path, secondResult.lastSuccessValue)
        verify(treeRoot, times(2)).createDirectory("reports")
    }

    @Test
    fun `saveFileToDirectory - should reply directory_create_failed when directory cannot be created`() {
        val treeRoot = mock(DocumentFile::class.java)
        `when`(treeRoot.findFile("reports")).thenReturn(null)
        `when`(treeRoot.createDirectory("reports")).thenReturn(null)

        val subdirPlugin = newPlugin { _, _ -> treeRoot }
        val result = callSaveFileToDirectory(subdirPlugin, "reports/file.txt")

        assertEquals(1, result.completionCount)
        assertEquals("directory_create_failed", result.lastErrorCode)
        assertEquals("Failed to create the target directory", result.lastErrorMessage)
    }

    @Test
    fun `saveFileToDirectory - should reply directory_create_failed when intermediate segment is a regular file`() {
        val treeRoot = mock(DocumentFile::class.java)
        val existingFile = mock(DocumentFile::class.java)
        `when`(existingFile.isDirectory).thenReturn(false)
        `when`(treeRoot.findFile("reports")).thenReturn(existingFile)

        val subdirPlugin = newPlugin { _, _ -> treeRoot }
        val result = callSaveFileToDirectory(subdirPlugin, "reports/file.txt")

        assertEquals(1, result.completionCount)
        assertEquals("directory_create_failed", result.lastErrorCode)
        assertEquals("Failed to create the target directory", result.lastErrorMessage)
    }

    @Test
    fun `saveFileToDirectory - should reply file_create_failed when file cannot be created`() {
        val treeRoot = mock(DocumentFile::class.java)
        `when`(treeRoot.createFile("text/plain", "file.txt")).thenReturn(null)

        val subdirPlugin = newPlugin { _, _ -> treeRoot }
        val result = callSaveFileToDirectory(subdirPlugin, "file.txt")

        assertEquals(1, result.completionCount)
        assertEquals("file_create_failed", result.lastErrorCode)
        assertEquals("Failed to create the target file", result.lastErrorMessage)
    }
}
