package com.mihomo.manager.mihomo_manager

import android.net.IpPrefix
import android.net.VpnService
import java.math.BigInteger
import java.net.InetAddress

/**
 * Fixed Android-only local-network bypass policy.
 *
 * This intentionally does not inspect the current physical network. The same
 * policy is applied every time Android creates the VPN interface.
 */
object TunRoutePlanner {
    data class Prefix(
        val address: InetAddress,
        val prefixLength: Int,
    ) {
        val familyBits: Int
            get() = address.address.size * 8
    }

    private data class Range(
        val start: BigInteger,
        val end: BigInteger,
    )

    private data class Cidr(
        val address: String,
        val prefixLength: Int,
    )

    private val localIpv4 = listOf(
        Cidr("10.0.0.0", 8),
        Cidr("172.16.0.0", 12),
        Cidr("192.168.0.0", 16),
        Cidr("169.254.0.0", 16),
    )

    private val localIpv6 = listOf(
        Cidr("fc00::", 7),
        Cidr("fe80::", 10),
    )

    fun localIpv4Prefixes(): List<Prefix> = parse(localIpv4)

    fun localIpv6Prefixes(): List<Prefix> = parse(localIpv6)

    /**
     * Adds the fixed local-network exclusions to an API 33+ VPN builder.
     */
    fun addApi33Exclusions(builder: VpnService.Builder, ipv6Enabled: Boolean) {
        localIpv4Prefixes().forEach { prefix ->
            builder.excludeRoute(IpPrefix(prefix.address, prefix.prefixLength))
        }
        if (ipv6Enabled) {
            localIpv6Prefixes().forEach { prefix ->
                builder.excludeRoute(IpPrefix(prefix.address, prefix.prefixLength))
            }
        }
    }

    /**
     * Adds the complement of the fixed local-network exclusions. Android
     * versions before API 33 do not expose Builder.excludeRoute(), so the VPN
     * receives only the public-side prefixes instead of a default route.
     */
    fun addPreApi33Routes(builder: VpnService.Builder, ipv6Enabled: Boolean) {
        complement(localIpv4Prefixes()).forEach { prefix ->
            builder.addRoute(prefix.address, prefix.prefixLength)
        }
        if (ipv6Enabled) {
            complement(localIpv6Prefixes()).forEach { prefix ->
                builder.addRoute(prefix.address, prefix.prefixLength)
            }
        }
    }

    private fun parse(values: List<Cidr>): List<Prefix> = values.map { value ->
        Prefix(InetAddress.getByName(value.address), value.prefixLength)
    }

    private fun complement(excluded: List<Prefix>): List<Prefix> {
        if (excluded.isEmpty()) return emptyList()
        val bits = excluded.first().familyBits
        require(excluded.all { it.familyBits == bits }) {
            "route prefixes must use one address family"
        }
        val ranges = excluded
            .map { toRange(it, bits) }
            .sortedBy { it.start }
            .fold(mutableListOf<Range>()) { merged, next ->
                val previous = merged.lastOrNull()
                if (previous == null || next.start > previous.end + BigInteger.ONE) {
                    merged += next
                } else if (next.end > previous.end) {
                    merged[merged.lastIndex] = previous.copy(end = next.end)
                }
                merged
            }

        val max = BigInteger.ONE.shiftLeft(bits).subtract(BigInteger.ONE)
        val result = mutableListOf<Prefix>()
        var cursor = BigInteger.ZERO
        ranges.forEach { range ->
            if (cursor < range.start) {
                result += cover(cursor, range.start - BigInteger.ONE, bits)
            }
            if (range.end >= cursor) cursor = range.end + BigInteger.ONE
        }
        if (cursor <= max) result += cover(cursor, max, bits)
        return result
    }

    private fun toRange(prefix: Prefix, bits: Int): Range {
        val value = BigInteger(1, prefix.address.address)
        val hostBits = bits - prefix.prefixLength
        val blockSize = BigInteger.ONE.shiftLeft(hostBits)
        val start = value.divide(blockSize).multiply(blockSize)
        return Range(start, start + blockSize - BigInteger.ONE)
    }

    private fun cover(start: BigInteger, end: BigInteger, bits: Int): List<Prefix> {
        val result = mutableListOf<Prefix>()
        var cursor = start
        while (cursor <= end) {
            val alignmentBits = if (cursor == BigInteger.ZERO) {
                bits
            } else {
                cursor.lowestSetBit
            }
            val remaining = end - cursor + BigInteger.ONE
            val remainingBits = remaining.bitLength() - 1
            val hostBits = minOf(alignmentBits, remainingBits)
            result += Prefix(toAddress(cursor, bits / 8), bits - hostBits)
            cursor += BigInteger.ONE.shiftLeft(hostBits)
        }
        return result
    }

    private fun toAddress(value: BigInteger, byteCount: Int): InetAddress {
        val raw = value.toByteArray()
        val result = ByteArray(byteCount)
        val sourceStart = maxOf(0, raw.size - byteCount)
        val sourceLength = raw.size - sourceStart
        raw.copyInto(result, byteCount - sourceLength, sourceStart)
        return InetAddress.getByAddress(result)
    }
}
