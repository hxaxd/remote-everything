(() => {
    if (performance.getEntriesByName('first-contentful-paint').length) {
        RemoteEverythingPaint.painted();
        return;
    }
    if (window.__remoteEverythingPaintObserver) return;
    const observer = new PerformanceObserver(list => {
        if (list.getEntries().some(entry => entry.name === 'first-contentful-paint')) {
            observer.disconnect();
            RemoteEverythingPaint.painted();
        }
    });
    window.__remoteEverythingPaintObserver = observer;
    observer.observe({ type: 'paint', buffered: true });
})();
