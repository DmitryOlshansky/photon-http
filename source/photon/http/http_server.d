/// An example "HTTP server" with poor usability but sensible performance
///
module photon.http.http_server;

import std.array, std.range, std.datetime, 
std.exception, std.format, std.uni,
std.algorithm, std.socket;

import core.stdc.stdlib, core.stdc.string, core.stdc.errno;
import core.thread, core.atomic, core.time;

import photon.http.state_machine, photon.http.http_parser;
import glow.xbuf;

private:

void putInt(Output)(ref Output sink, long value) {
	immutable table = "0123456789";
	char[16] buf=void;
	size_t i = 16;
	do {
		buf[--i] = table[value % 10];
		value /= 10;
	} while(value);
	sink.put(buf[i..$]);
}

public enum HttpStatus : int {
	Continue = 100,
	SwitchingProtocols = 101,
	Processing = 102,
	EarlyHints = 103,
	OK = 200,
	Created = 201,
	Accepted = 202,
	NonAuthoritativeInformation = 203,
	NoContent = 204,
	ResetContent = 205,
	PartialContent = 206,
	MultiStatus = 207,
	AlreadyReported = 208,
	MultipleChoices = 300,
	MovedPermanently = 301,
	Found = 302,
	SeeOther = 303,
	NotModified = 304,
	TemporaryRedirect = 307,
	PermanentRedirect = 308,
	BadRequest = 400,
	Unathorized = 401,
	PaymentRequried = 402,
	Forbidden = 403,
	NotFound = 404,
	MethodNotAllowed = 405,
	NotAcceptable = 406,
	ProxyAutherticationRequried = 407,
	RequestTimeout = 408,
	Conflict = 409,
	Gone = 410,
	LengthRequired = 411,
	PreconditionFailed = 412,
	ContentTooLarge = 413,
	UriTooLong = 414,
	UnsupportedMediaType = 415,
	RangeNotSatisfiable = 416,
	ExpectationFailed = 417,
	ImATeapot = 418,
	MisdirectedRequest = 421,
	Locked = 423,
	FailedDependency = 424,
	TooEarly = 425,
	UpgradeRequired = 426,
	PreconditionRequired = 428,
	TooManyRequests = 429,
	RequestHeaderFieldsTooLarge = 431,
	UnavailableForLegalReasons = 451,
	InternalServerError = 500,
	NotImplemented = 501,
	BadGateway = 502,
	ServiceUnavailable = 503,
	GatewayTimeout = 504,
	HttpVersionNotSupported = 505,
	VariantAlsoNegotiates = 506,
	InsufficientStorage = 507,
	LoopDetected = 508,
	NotExtended = 510,
	NetworkAuthenticationRequired = 511
}

immutable string[600] statusMessages;

public abstract class HttpProcessor {
	Socket sock;
	Buffer!char output;
	bool connectionClose;
    
	this(Socket sock) {
		this.sock = sock;
		try {
			sock.setOption(SocketOptionLevel.TCP, SocketOption.TCP_NODELAY, true);
		} catch(Exception e) { } // not tcp socket
		output = Buffer!char(256);
	}

	void respondWith(const(char)[] range, int status, HttpHeader[] headers) {
		output ~= "HTTP/1.1 ";
		auto statusMessage = statusMessages[status];
		putInt(output, status);		
		output ~= " ";
		output ~= statusMessage;
		output ~= "\r\n";
		foreach (header; headers)
		{
			output ~= header.key;
			output ~= ": ";
			output ~= header.value;
			output ~= "\r\n";
		}
		output ~= "Server: photon-http\r\n";
		auto t = atomicLoad(httpDate);
		output ~= cast(const char[])*t;
		if (connectionClose) {
			output ~= "Connection: close\r\n";
		}
		output ~= "Content-Length: ";
		putInt(output, range.length);
		output ~= "\r\n";
		output ~= "\r\n";
		output ~= range;
		if (output.length > 8096) flush();
	}

	void respondWith(InputRange!dchar range, int status, HttpHeader[] headers) {
		char[] buf;
		foreach (el; range){
			buf ~= el;
		}
		respondWith(buf, status, headers);
	}

	void flush() {
		sock.send(output.data);
		output.clear();
	}

    void handle(HttpRequest req);

	int read(ubyte[] s) nothrow {
		try {
			return cast(int)sock.receive(s);
		} catch(Throwable e) {
			assert(false);
		}
	}

	void run() {
		XBuf buf = XBuf(8096, 1024, &this.read);
		Parser parser = Parser(move(buf));
	L_serving:
		for (;;) {
			HttpRequest request;
			for (;;) {
				int r = parser.parse(request);
				if (r == 1) {
					break;
				}
				else if (r == 0) {
					if (output.length) flush();
					parser.compact();
					r = parser.load();
				}
				if (r == 0) break L_serving;
				else if (r < 0) {
					if (parser.error.ptr) {
						throw new Exception("Failed during http parsing: %s".format(parser.error));
					}
					// the client dropped the connection between two requests, nothing to report
					if (parser.atRequestStart && !wouldHaveBlocked()) break L_serving;
					auto zstr = strerror(errno);
					throw new Exception("I/O error %s".format(zstr[0..strlen(zstr)]));
				}
			}
			connectionClose = parser.connectionClose;
			handle(request);
			parser.reset();
			if (connectionClose) {
				if (output.length) flush();
				break;
			}
		}
	}
}

shared const(char)[]* httpDate;

shared static this() {
	statusMessages[] = "Unknown";
	with(HttpStatus) {
		statusMessages[Continue] = "Continue";
		statusMessages[SwitchingProtocols] = "Switching Protocols";
		statusMessages[Processing] = "Processing";
		statusMessages[EarlyHints] = "Early Hints";
		statusMessages[OK] = "OK";
		statusMessages[Created] = "Created";
		statusMessages[Accepted] = "Accepted";
		statusMessages[NonAuthoritativeInformation] = "Non-Authoritative Information";
		statusMessages[NoContent] = "No Content";
		statusMessages[ResetContent] = "Reset Content";
		statusMessages[PartialContent] = "Partial Content";
		statusMessages[MultiStatus] = "Multi-Status";
		statusMessages[AlreadyReported] = "Already Reported";
		statusMessages[MultipleChoices] = "Multiple Choices";
		statusMessages[MovedPermanently] = "Moved Permanently";
		statusMessages[Found] = "Found";
		statusMessages[SeeOther] = "See Other";
		statusMessages[NotModified] = "Not Modified";
		statusMessages[TemporaryRedirect] = "Temporary Redirect";
		statusMessages[PermanentRedirect] = "Permanent Redirect";
		statusMessages[BadRequest] = "Bad Request";
		statusMessages[Unathorized] = "Unathorized";
		statusMessages[PaymentRequried] = "Payment Requried";
		statusMessages[Forbidden] = "Forbidden";
		statusMessages[NotFound] = "Not Found";
		statusMessages[MethodNotAllowed] = "Method Not Allowed";
		statusMessages[NotAcceptable] = "Not Acceptable";
		statusMessages[ProxyAutherticationRequried] = "Proxy Authertication Requried";
		statusMessages[RequestTimeout] = "Request Timeout";
		statusMessages[Conflict] = "Conflict";
		statusMessages[Gone] = "Gone";
		statusMessages[LengthRequired] = "Length Required";
		statusMessages[PreconditionFailed] = "Precondition Failed";
		statusMessages[ContentTooLarge] = "Content Too Large";
		statusMessages[UriTooLong] = "URI Too Long";
		statusMessages[UnsupportedMediaType] = "Unsupported Media Type";
		statusMessages[RangeNotSatisfiable] = "Range Not Satisfiable";
		statusMessages[ExpectationFailed] = "Expectation Failed";
		statusMessages[ImATeapot] = "I'm a teapot";
		statusMessages[MisdirectedRequest] = "Misdirected Request";
		statusMessages[Locked] = "Locked";
		statusMessages[FailedDependency] = "Failed Dependency";
		statusMessages[TooEarly] = "Too Early";
		statusMessages[UpgradeRequired] = "Upgrade Required";
		statusMessages[PreconditionRequired] = "Precondition Required";
		statusMessages[TooManyRequests] = "Too Many Requests";
		statusMessages[RequestHeaderFieldsTooLarge] = "Request Header Fields Too Large";
		statusMessages[UnavailableForLegalReasons] = "Unavailable For Legal Reasons";
		statusMessages[InternalServerError] = "Internal Server Error";
		statusMessages[NotImplemented] = "Not Implemented";
		statusMessages[BadGateway] = "Bad Gateway";
		statusMessages[ServiceUnavailable] = "Service Unavailable";
		statusMessages[GatewayTimeout] = "Gateway Timeout";
		statusMessages[HttpVersionNotSupported] = "Http Version Not Supported";
		statusMessages[VariantAlsoNegotiates] = "Variant Also Negotiates";
		statusMessages[InsufficientStorage] = "Insufficient Storage";
		statusMessages[LoopDetected] = "Loop Detected";
		statusMessages[NotExtended] = "Not Extended";
		statusMessages[NetworkAuthenticationRequired] = "Network Authentication Required";
	}
	Thread httpDateThread;
    Appender!(char[])[3] bufs;
    const(char)[][3] targets;
    {
        auto date = Clock.currTime!(ClockType.coarse)(UTC());
        size_t sz = writeDateHeader(bufs[0], date);
        targets[0] = bufs[0].data;
        atomicStore(httpDate, cast(shared)&targets[0]);
    }
    httpDateThread = new Thread({
        size_t cur = 1;
        for(;;){ 
            bufs[cur].clear();
            auto date = Clock.currTime!(ClockType.coarse)(UTC());
            writeDateHeader(bufs[cur], date);
            targets[cur] = cast(const)bufs[cur].data;
            atomicStore(httpDate, cast(shared)&targets[cur]);
            if (++cur == 3) cur = 0;
            Thread.sleep(250.msecs);
        }
    });
	httpDateThread.isDaemon = true;
    cast()httpDateThread.start(); 
}



// ==================================== IMPLEMENTATION DETAILS ==============================================
private:

struct ScratchPad {
	ubyte* ptr;
	size_t capacity;
	size_t last, current;

	this(size_t size) {
		ptr = cast(ubyte*)malloc(size);
		capacity = size;
	}

	void put(const(ubyte)[] slice)
	{
		enforce(current + slice.length <= capacity, "HTTP headers too long");
		ptr[current..current+slice.length] = slice[];
		current += slice.length;
	}

	const(ubyte)[] slice()
	{
		auto data = ptr[last..current];
		last = current;
		return data;
	}

	const(char)[] sliceStr()
	{
		return cast(const(char)[])slice;
	}

	void reset()
	{
		current = 0;
		last = 0;
	}

	@disable this(this);

	~this() {
		free(ptr);
		ptr = null;
	}
}

unittest
{
	auto pad = ScratchPad(1024);
	pad.put([1, 2, 3, 4]);
	pad.put([5, 6, 7]);
	assert(pad.slice == cast(ubyte[])[1, 2, 3, 4, 5, 6, 7]);
	pad.put([8, 9, 0]);
	assert(pad.slice == cast(ubyte[])[8, 9, 0]);
	pad.reset();
	assert(pad.slice == []);
	pad.put([3, 2, 1]);
	assert(pad.slice == cast(ubyte[])[3, 2, 1]);
}


string dayAsString(DayOfWeek day) {
    final switch(day) with(DayOfWeek) {
        case mon: return "Mon";
        case tue: return "Tue";
        case wed: return "Wed";
        case thu: return "Thu";
        case fri: return "Fri";
        case sat: return "Sat";
        case sun: return "Sun";
    }
}

string monthAsString(Month month){
    final switch(month) with (Month) {
        case jan: return "Jan";
        case feb: return "Feb";
        case mar: return "Mar";
        case apr: return "Apr";
        case may: return "May";
        case jun: return "Jun";
        case jul: return "Jul";
        case aug: return "Aug";
        case sep: return "Sep";
        case oct: return "Oct";
        case nov: return "Nov";
        case dec: return "Dec";
    }
}

size_t writeDateHeader(Output, D)(ref Output sink, D date){
    string weekDay = dayAsString(date.dayOfWeek);
    string month = monthAsString(date.month);
    return formattedWrite(sink,
        "Date: %s, %02s %s %04s %02s:%02s:%02s GMT\r\n",
        weekDay, date.day, month, date.year,
        date.hour, date.minute, date.second
    );
}

unittest
{
	import std.conv, std.regex, std.stdio;
	import core.thread;

	static struct TestCase {
		string raw;
		HttpMethod method;
		string reqBody;
		HttpHeader[] expected;
		string respPat;
	}

	static class TestHttpProcessor : HttpProcessor {
		TestCase[] cases;

		this(Socket sock, TestCase[] cases) {
			super(sock);
			this.cases = cases;
		}

		override void handle(HttpRequest req) {
			assert(req.method == cases.front.method, text(req.method));
			assert(req.headers == cases.front.expected, text("Unexpected:", req.headers));
			respondWith(cast(char[])req.body_, 200, []);
			cases.popFront();
		}
	}


	auto groups = [
		[
			TestCase("GET /test HTTP/1.1\r\n" ~
	         "Host: host\r\n" ~
	         "Accept: */*\r\n" ~
	         "Connection: close\r\n" ~
	         "Content-Length: 5\r\n" ~
	         "\r\nHELLO",
	         HttpMethod.GET,
	         "HELLO",
	         [ HttpHeader("Host", "host"), HttpHeader("Accept", "*/*"), HttpHeader("Connection", "close"), HttpHeader("Content-Length", "5")],
	         `HTTP/1.1 200 OK\r\nServer: photon-http\r\nDate: .* GMT\r\nConnection: close\r\nContent-Length: 5\r\n\r\nHELLO`
         	)
		],
		[
			TestCase("POST /test2 HTTP/1.1\r\n" ~
	         "Host: host\r\n" ~
	         "Accept: */*\r\n" ~
	         "Content-Length: 2\r\n" ~
	         "\r\nHI",
	         HttpMethod.POST,
	         "HI",
	         [ HttpHeader("Host", "host"), HttpHeader("Accept", "*/*"), HttpHeader("Content-Length", "2")],
	         `HTTP/1.1 200 OK\r\nServer: photon-http\r\nDate: .* GMT\r\nContent-Length: 2\r\n\r\nHI`
         	),
         	TestCase("GET /test3 HTTP/1.1\r\n" ~
	         "Host: host2\r\n" ~
	         "Accept: */*\r\n" ~
			 "X-api-key: " ~ 'x'.repeat(1000).array.idup ~ "\r\n" ~
	         "Content-Length: 10000\r\n" ~
	         "\r\n" ~ 'X'.repeat(10_000).array.idup,
	         HttpMethod.GET,
	         'X'.repeat(10_000).array.idup,
	         [ HttpHeader("Host", "host2"), HttpHeader("Accept", "*/*"), HttpHeader("X-api-key", 'x'.repeat(1000).array), HttpHeader("Content-Length", "10000")],
	         `HTTP/1.1 200 OK\r\nServer: photon-http\r\nDate: .* GMT\r\nContent-Length: 10000\r\n\r\n`~'X'.repeat(10_000).array.idup
         	)
		]
	];

	void testGroup(void delegate(size_t, TestCase[], Socket) dg) {
		foreach (i, series; groups) {
			Socket[2] pair = socketPair();
			auto serv = new TestHttpProcessor(pair[1], series);
			auto t = new Thread({
				try {
					serv.run();
				} 
				catch(Throwable t) {
					stderr.writeln("Server failed: ", t);
					throw t;
				}
			});
			t.start();
			try {
				dg(i, series, pair[0]);
			} finally { 
				pair[0].close();
				t.join();
			}
		}
	}
	
	testGroup((size_t i, TestCase[] series, Socket sock) {
		char[] buf = new char[1024_000];
		foreach(j, tc; series) {
			if (tc.raw.length < 1000) {
				for (size_t k = 0; k < tc.raw.length; k++) {
					Thread.sleep(1.msecs);
					sock.send(tc.raw[k..k+1]);
				}
			} else {
				for (size_t k = 0; k < tc.raw.length; k += 1000) {
					Thread.sleep(1.msecs);
					sock.send(tc.raw[k..min(k+1000, tc.raw.length)]);
				}
			}
			size_t resp = sock.receive(buf[]);
			if (!buf[0..resp].matchFirst(tc.respPat)) {
				writeln(buf[0..resp]);
				assert(false, text("test series:", i, "\ntest case ", j, "\n", buf[0..resp]));
			}
		}
	});

	testGroup((size_t i, TestCase[] series, Socket sock) {
		char[] buf = new char[1024_000];
		char[] reqs = reduce!((acc, t) => acc ~ t.raw)(new char[0], series);
		sock.send(reqs[0..min(100, $)]);
		Thread.sleep(100.msecs);
		sock.send(reqs[min(100, $)..$]);
		Thread.sleep(100.msecs);
		size_t resp = sock.receive(buf[]);
		size_t ofs = 0;
		foreach (j, tc; series) {
			auto m = buf[ofs..resp].matchFirst(tc.respPat);
			if (!m) {
				writeln(buf[0..resp]);
				assert(false, text("test series:", i, "\ntest case ", j, "\n", buf[0..resp]));
			}
			ofs = m.hit.ptr + m.hit.length - buf.ptr;
		}
	});
}

// A client that drops the connection (TCP reset) after its last complete request is
// a normal end of a keep-alive connection, but one that drops it in the middle of a request is an error
unittest
{
	import core.thread;

	static class OkProcessor : HttpProcessor {
		this(Socket sock) { super(sock); }

		override void handle(HttpRequest req) {
			respondWith("OK", 200, []);
		}
	}

	// serve one TCP connection, reset it from the client side and return what run() threw
	Throwable resetAfter(string request, bool awaitResponse) {
		auto listener = new TcpSocket();
		scope(exit) listener.close();
		listener.bind(new InternetAddress("127.0.0.1", InternetAddress.PORT_ANY));
		listener.listen(1);
		auto client = new TcpSocket();
		client.connect(listener.localAddress);
		auto conn = listener.accept();
		scope(exit) conn.close();
		Throwable failure;
		auto t = new Thread({
			try {
				new OkProcessor(conn).run();
			}
			catch(Throwable e) {
				failure = e;
			}
		});
		t.start();
		client.send(request);
		if (awaitResponse) {
			char[1024] buf;
			assert(client.receive(buf[]) > 0);
		} else {
			Thread.sleep(100.msecs); // let the server read what was sent before it is reset
		}
		Linger linger;
		linger.on = 1;
		linger.time = 0; // close() sends a reset instead of a FIN
		client.setOption(SocketOptionLevel.SOCKET, SocketOption.LINGER, linger);
		client.close();
		t.join();
		return failure;
	}

	auto complete = resetAfter("GET / HTTP/1.1\r\nHost: host\r\n\r\n", true);
	assert(complete is null, complete.msg);
	auto partial = resetAfter("GET / HTTP/1.1\r\nHost: host\r\n", false);
	assert(partial !is null);
}
