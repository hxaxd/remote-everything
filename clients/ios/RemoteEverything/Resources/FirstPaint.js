(() => {
    const painted = () => window.webkit.messageHandlers.RemoteEverythingPaint.postMessage('painted');
    if (performance.getEntriesByName('first-contentful-paint').length) {
        painted();
        return;
    }
    const observer = new PerformanceObserver(list => {
        if (list.getEntries().some(entry => entry.name === 'first-contentful-paint')) {
            observer.disconnect();
            painted();
        }
    });
    observer.observe({ type: 'paint', buffered: true });
})();
